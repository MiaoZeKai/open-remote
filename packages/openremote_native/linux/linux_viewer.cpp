// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

#include "linux_viewer.h"

#include <epoxy/egl.h>
#include <epoxy/gl.h>
#include <drm_fourcc.h>
#include <va/va.h>
#include <va/va_drmcommon.h>
#include <opus/opus.h>
#include <unistd.h>
#include <cstring>
#include <atomic>
#include <cstdio>
#include <mutex>
#include <vector>
extern "C" {
#include <libavcodec/avcodec.h>
#include <libavutil/hwcontext_vaapi.h>
#include <libswscale/swscale.h>
}

namespace {
// VA exports two NV12 planes. Import separately so desktop GL does not
// depend on GL_OES_EGL_image_external or the driver's implicit YUV matrix.
struct Presenter {
  GLuint output = 0, program = 0;
  int width = 0, height = 0;
  SwsContext* conversion = nullptr;
  std::vector<uint8_t> rgba;
  ~Presenter() { sws_freeContext(conversion); }

  bool InitShader() {
    if (program) return true;
    const char* vertex = R"(#version 150
      out vec2 uv;
      void main(){
        uv=vec2((gl_VertexID<<1)&2, gl_VertexID&2);
        gl_Position=vec4(uv*2.0-1.0,0,1);
      })";
    const char* fragment = R"(#version 150
      in vec2 uv;
      uniform sampler2D luma, chroma;
      out vec4 rgba;
      void main(){
        float y=(texture(luma,uv).r-16./255.)*255./219.;
        vec2 c=(texture(chroma,uv).rg-vec2(128./255.))*255./224.;
        rgba=vec4(y+1.5748*c.y,y-.1873*c.x-.4681*c.y,y+1.8556*c.x,1);
      })";
    program = glCreateProgram();
    for (auto type : {GL_VERTEX_SHADER, GL_FRAGMENT_SHADER}) {
      auto shader = glCreateShader(type);
      glShaderSource(shader, 1, type == GL_VERTEX_SHADER ? &vertex : &fragment, nullptr);
      glCompileShader(shader);
      glAttachShader(program, shader);
      glDeleteShader(shader);
    }
    glLinkProgram(program);
    GLint ok = 0;
    glGetProgramiv(program, GL_LINK_STATUS, &ok);
    if (!ok) { glDeleteProgram(program); program = 0; }
    return ok;
  }

  static void Bind(GLuint name) {
    glBindTexture(GL_TEXTURE_2D, name);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
  }

  bool Import(AVFrame* frame) {
    auto display = eglGetCurrentDisplay();
    if (display == EGL_NO_DISPLAY || !epoxy_has_egl_extension(display, "EGL_EXT_image_dma_buf_import") ||
        !epoxy_has_gl_extension("GL_OES_EGL_image") || !InitShader()) return false;
    auto* pool = reinterpret_cast<AVHWFramesContext*>(frame->hw_frames_ctx->data);
    auto va = static_cast<AVVAAPIDeviceContext*>(pool->device_ctx->hwctx)->display;
    auto surface = static_cast<VASurfaceID>(reinterpret_cast<uintptr_t>(frame->data[3]));
    VADRMPRIMESurfaceDescriptor desc{};
    if (vaSyncSurface(va, surface) != VA_STATUS_SUCCESS ||
        vaExportSurfaceHandle(va, surface, VA_SURFACE_ATTRIB_MEM_TYPE_DRM_PRIME_2,
          VA_EXPORT_SURFACE_READ_ONLY | VA_EXPORT_SURFACE_SEPARATE_LAYERS, &desc) != VA_STATUS_SUCCESS)
      return false;
    bool ok = desc.num_layers == 2 && desc.fourcc == VA_FOURCC_NV12;
    GLint oldActive, oldBindings[2]{};
    glGetIntegerv(GL_ACTIVE_TEXTURE, &oldActive);
    GLuint planes[2];
    glGenTextures(2, planes);
    for (int i = 0; i < 2; ++i) {
      glActiveTexture(GL_TEXTURE0+i);
      glGetIntegerv(GL_TEXTURE_BINDING_2D, &oldBindings[i]);
      if (!ok) continue;
      auto& layer = desc.layers[i];
      auto& obj = desc.objects[layer.object_index[0]];
      std::vector<EGLint> attrs = {
        EGL_WIDTH, width >> i, EGL_HEIGHT, height >> i,
        EGL_LINUX_DRM_FOURCC_EXT, int(layer.drm_format),
        EGL_DMA_BUF_PLANE0_FD_EXT, obj.fd,
        EGL_DMA_BUF_PLANE0_OFFSET_EXT, int(layer.offset[0]),
        EGL_DMA_BUF_PLANE0_PITCH_EXT, int(layer.pitch[0])};
      if (obj.drm_format_modifier != DRM_FORMAT_MOD_INVALID &&
          epoxy_has_egl_extension(display, "EGL_EXT_image_dma_buf_import_modifiers")) {
        attrs.insert(attrs.end(), {EGL_DMA_BUF_PLANE0_MODIFIER_LO_EXT, int(obj.drm_format_modifier),
          EGL_DMA_BUF_PLANE0_MODIFIER_HI_EXT, int(obj.drm_format_modifier >> 32)});
      }
      attrs.push_back(EGL_NONE);
      auto image = eglCreateImageKHR(display, EGL_NO_CONTEXT, EGL_LINUX_DMA_BUF_EXT, nullptr, attrs.data());
      if (image == EGL_NO_IMAGE_KHR) { ok = false; continue; }
      Bind(planes[i]);
      glEGLImageTargetTexture2DOES(GL_TEXTURE_2D, image);
      ok = glGetError() == GL_NO_ERROR;
      eglDestroyImageKHR(display, image);
    }
    for (unsigned i = 0; i < desc.num_objects; ++i) close(desc.objects[i].fd);
    if (ok) {
      GLint viewport[4], previous, target, vao;
      glGetIntegerv(GL_VIEWPORT, viewport);
      glGetIntegerv(GL_CURRENT_PROGRAM, &previous);
      glGetIntegerv(GL_DRAW_FRAMEBUFFER_BINDING, &target);
      glGetIntegerv(GL_VERTEX_ARRAY_BINDING, &vao);
      GLuint fbo, quad;
      glGenFramebuffers(1, &fbo);
      glBindFramebuffer(GL_DRAW_FRAMEBUFFER, fbo);
      glFramebufferTexture2D(GL_DRAW_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, output, 0);
      glGenVertexArrays(1, &quad);
      glBindVertexArray(quad);
      const GLenum states[] = {GL_BLEND, GL_SCISSOR_TEST, GL_DEPTH_TEST, GL_STENCIL_TEST, GL_CULL_FACE};
      bool enabled[5];
      for (int i=0;i<5;++i) { enabled[i]=glIsEnabled(states[i]); glDisable(states[i]); }
      glViewport(0, 0, width, height);
      glUseProgram(program);
      glUniform1i(glGetUniformLocation(program, "luma"), 0);
      glUniform1i(glGetUniformLocation(program, "chroma"), 1);
      glDrawArrays(GL_TRIANGLES, 0, 3);
      ok = glGetError() == GL_NO_ERROR;
      for (int i=0;i<5;++i) if (enabled[i]) glEnable(states[i]);
      glUseProgram(previous);
      glBindVertexArray(vao);
      glBindFramebuffer(GL_DRAW_FRAMEBUFFER, target);
      glViewport(viewport[0],viewport[1],viewport[2],viewport[3]);
      glDeleteFramebuffers(1, &fbo);
      glDeleteVertexArrays(1, &quad);
    }
    for (int i=0;i<2;++i) {
      glActiveTexture(GL_TEXTURE0+i);
      glBindTexture(GL_TEXTURE_2D,oldBindings[i]);
    }
    glActiveTexture(oldActive);
    glDeleteTextures(2,planes);
    return ok;
  }

  bool Upload(AVFrame* frame) {
    if (!output) {
      glGenTextures(1, &output);
      Bind(output);
    } else {
      glBindTexture(GL_TEXTURE_2D, output);
    }
    if (width != frame->width || height != frame->height) {
      width = frame->width;
      height = frame->height;
      glTexImage2D(GL_TEXTURE_2D,0,GL_RGBA8,width,height,0,GL_RGBA,GL_UNSIGNED_BYTE,nullptr);
    }
    AVFrame* copy = nullptr;
    if (frame->format == AV_PIX_FMT_VAAPI) {
      if (Import(frame)) return true;
      copy = av_frame_alloc();
      if (!copy || av_hwframe_transfer_data(copy, frame, 0)<0) { av_frame_free(&copy); return false; }
      frame = copy;
    }
    // Conversion only. Flutter always scales the texture on the GPU.
    conversion = sws_getCachedContext(conversion,width,height,AVPixelFormat(frame->format),width,height,
                              AV_PIX_FMT_RGBA,SWS_POINT,nullptr,nullptr,nullptr);
    rgba.resize(size_t(width)*height*4 + 64);
    uint8_t* pixels[] = {rgba.data(),nullptr,nullptr,nullptr};
    int stride[] = {width*4,0,0,0};
    bool ok = conversion && sws_scale(conversion,frame->data,frame->linesize,0,height,pixels,stride)==height;
    if (ok) glTexSubImage2D(GL_TEXTURE_2D,0,0,0,width,height,GL_RGBA,GL_UNSIGNED_BYTE,rgba.data());

    av_frame_free(&copy);
    return ok;
  }
};

struct Media {
  Presenter presenter;
  std::atomic<uint64_t> decoded{0}, presented{0};
  std::atomic<int> gaps50{0}, gaps100{0};
  gint64 lastOutput = 0;
  gint64 sampleStart = 0;
  uint64_t priorDecoded = 0, priorPresented = 0;

  // Called only on the ordered video lane. Keep file I/O, the platform
  // response and AVFrame destruction outside the raster handoff lock.
  void NoteFrame(FlValue* result) {
    const auto count = ++decoded;
    const auto now = g_get_monotonic_time();
    const auto taken = presented.load();
    if (!sampleStart || now - sampleStart >= G_USEC_PER_SEC) {
      if (sampleStart) {
        double scale = double(G_USEC_PER_SEC) / (now - sampleStart);
        fl_value_set_string_take(result,"decodeFps",fl_value_new_float((count-priorDecoded)*scale));
        fl_value_set_string_take(result,"outputGapsOver50Ms",fl_value_new_int(gaps50.exchange(0)));
        fl_value_set_string_take(result,"outputGapsOver100Ms",fl_value_new_int(gaps100.exchange(0)));
        fl_value_set_string_take(result,"textureFps",fl_value_new_float((taken-priorPresented)*scale));
      }
      sampleStart = now;
      priorDecoded = count;
      priorPresented = taken;
    }
  }
  std::mutex lock;
  AVFrame* latest = nullptr;
  AVCodecContext* codec = nullptr;
  OpusDecoder* opus = nullptr;
  GSubprocess* player = nullptr;
  bool hardware = true;
  ~Media() {
    if (opus) opus_decoder_destroy(opus);
    g_clear_object(&player);
    av_frame_free(&latest);
    avcodec_free_context(&codec);
  }

  void Audio(const uint8_t* data, int n) {
    if (!opus) opus = opus_decoder_create(48000,2,nullptr);
    if (!opus) return;
    int16_t pcm[5760*2];
    int samples = opus_decode(opus,data,n,pcm,5760,0);
    if (samples<=0) return;
    if (!player) {
      // --raw is required for stdin ("-"); without it pw-cat treats "-" as an
      // audio file and libsndfile fails with "Format not recognised", leaving
      // the viewer silent. Fall back to pacat (PulseAudio/PipeWire-pulse).
      player = g_subprocess_new(G_SUBPROCESS_FLAGS_STDIN_PIPE,nullptr,
          "pw-cat","--playback","--raw","--rate=48000","--channels=2","--format=s16","--latency=40ms","-",nullptr);
      if (!player)
        player = g_subprocess_new(G_SUBPROCESS_FLAGS_STDIN_PIPE,nullptr,
            "pacat","--playback","--raw","--rate=48000","--channels=2","--format=s16le","--latency-msec=40",nullptr);
    }
    if (player && !g_output_stream_write_all(g_subprocess_get_stdin_pipe(player),pcm,samples*4,nullptr,nullptr,nullptr))
      g_clear_object(&player);
  }

  bool Open() {
    auto* decoder = avcodec_find_decoder(AV_CODEC_ID_H264);
    if (!decoder) return false;
    codec = avcodec_alloc_context3(decoder);
    if (!codec) return false;
    codec->thread_count = 2;
    codec->thread_type = FF_THREAD_SLICE;
    if (hardware && av_hwdevice_ctx_create(&codec->hw_device_ctx,AV_HWDEVICE_TYPE_VAAPI,nullptr,nullptr,0)==0) {
      codec->get_format=[](AVCodecContext*,const AVPixelFormat* formats) {
        for(auto* f=formats; *f!=AV_PIX_FMT_NONE; ++f)
          if(*f==AV_PIX_FMT_VAAPI)return *f;
        return AV_PIX_FMT_NONE;
      };
    } else hardware=false;
    if (avcodec_open2(codec,decoder,nullptr)==0) return true;
    avcodec_free_context(&codec);
    return false;
  }

  FlValue* Video(const uint8_t* bytes, int n) {
    AVPacket* packet=av_packet_alloc();
    if (!packet || av_new_packet(packet,n)<0) { av_packet_free(&packet); return nullptr; }
    memcpy(packet->data,bytes,n);
    AVFrame* frame=av_frame_alloc();
    int status=AVERROR_INVALIDDATA;
    while(frame) {
      if (codec || Open()) {
        status=avcodec_send_packet(codec,packet);
        if (status>=0) status=avcodec_receive_frame(codec,frame);
      }
      if (status>=0 || status==AVERROR(EAGAIN) || !hardware) break;
      avcodec_free_context(&codec);
      hardware=false;
    }
    av_packet_free(&packet);
    if (status<0) { av_frame_free(&frame); return nullptr; }
    auto* result=fl_value_new_map();
    fl_value_set_string_take(result,"width",fl_value_new_int(frame->width));
    fl_value_set_string_take(result,"height",fl_value_new_int(frame->height));
    fl_value_set_string_take(result,"decoder",fl_value_new_string(frame->format==AV_PIX_FMT_VAAPI ?
        "H.264 · FFmpeg VAAPI (GPU)" : "H.264 · FFmpeg (CPU / software)"));
    {
      std::lock_guard<std::mutex> guard(lock);
      std::swap(latest, frame);
    }
    av_frame_free(&frame);
    NoteFrame(result);
    return result;
  }
};
}  // namespace

typedef struct _RemoteTexture { FlTextureGL parent; Media* media; } RemoteTexture;
typedef struct _RemoteTextureClass { FlTextureGLClass parent; } RemoteTextureClass;
G_DEFINE_TYPE(RemoteTexture, remote_texture, fl_texture_gl_get_type())

static void remote_texture_init(RemoteTexture* self) { self->media = new Media; }
static void remote_texture_class_init(RemoteTextureClass* klass) {
  G_OBJECT_CLASS(klass)->finalize=[](GObject* obj){
    delete reinterpret_cast<RemoteTexture*>(obj)->media;
    G_OBJECT_CLASS(remote_texture_parent_class)->finalize(obj);
  };
  FL_TEXTURE_GL_CLASS(klass)->populate=[](FlTextureGL* texture,uint32_t* target,uint32_t* name,
                                         uint32_t* width,uint32_t* height,GError**)->gboolean {
    auto* m=reinterpret_cast<RemoteTexture*>(texture)->media;
    AVFrame* frame;
    {
      std::lock_guard<std::mutex> guard(m->lock);
      frame=m->latest;
      m->latest=nullptr;
    }
    auto& p=m->presenter;
    if(frame) {
      GLint binding;
      glGetIntegerv(GL_TEXTURE_BINDING_2D,&binding);
      bool ok=p.Upload(frame);
      glBindTexture(GL_TEXTURE_2D,binding);
      av_frame_free(&frame);
      if(!ok) return FALSE;
      const auto now = g_get_monotonic_time();
      if (m->lastOutput && now - m->lastOutput > 50000) ++m->gaps50;
      if (m->lastOutput && now - m->lastOutput > 100000) ++m->gaps100;
      m->lastOutput = now;
      ++m->presented;
    }
    *target=GL_TEXTURE_2D; *name=p.output; *width=p.width; *height=p.height;
    return p.output!=0;
  };
}

// One ordered queue per codec per texture. The platform thread never
// waits for pw-cat, and its pipe cannot block the H.264 decoder.
struct Work {
  FlTextureRegistrar* registrar;
  FlMethodCall* call;
  RemoteTexture* texture;
  ~Work(){g_object_unref(registrar);g_object_unref(call);g_object_unref(texture);}
};

bool HandleMedia(FlTextureRegistrar* registrar,FlMethodCall* call) {
  const char* method=fl_method_call_get_name(call);
  auto* args=fl_method_call_get_args(call);
  if (!strcmp(method,"createTexture")) {
    auto* t=FL_TEXTURE(g_object_new(remote_texture_get_type(),nullptr));
    if (!fl_texture_registrar_register_texture(registrar,t)) {
      fl_method_call_respond_error(call,"texture_failed",nullptr,nullptr,nullptr);
    } else {
      g_autoptr(FlValue) id=fl_value_new_int(fl_texture_get_id(t));
      fl_method_call_respond_success(call,id,nullptr);
    }
    g_object_unref(t);
    return true;
  }
  bool dispose=!strcmp(method,"disposeTexture");
  if (!dispose && strcmp(method,"media"))return false;
  auto id=fl_value_get_int(dispose?args:fl_value_lookup_string(args,"texture"));
  auto* t=FL_TEXTURE_REGISTRAR_GET_IFACE(registrar)->lookup_texture(registrar,id);
  if(!t || !G_TYPE_CHECK_INSTANCE_TYPE(t,remote_texture_get_type())){
    fl_method_call_respond_error(call,"no_session",nullptr,nullptr,nullptr);
  }else if(dispose){
    fl_texture_registrar_unregister_texture(registrar,t);
    fl_method_call_respond_success(call,nullptr,nullptr);
  }else{
    auto* w=new Work{FL_TEXTURE_REGISTRAR(g_object_ref(registrar)),FL_METHOD_CALL(g_object_ref(call)),
                     reinterpret_cast<RemoteTexture*>(g_object_ref(t))};
    auto* task=g_task_new(nullptr,nullptr,[](GObject*,GAsyncResult* result,gpointer user){
      auto* w=static_cast<Work*>(user);
      g_autoptr(FlValue) value=static_cast<FlValue*>(g_task_propagate_pointer(G_TASK(result),nullptr));
      if (value) {
        fl_texture_registrar_mark_texture_frame_available(w->registrar, FL_TEXTURE(w->texture));
      }
      fl_method_call_respond_success(w->call,value,nullptr);
      delete w;
    },w);
    g_task_set_task_data(task,w,nullptr);
    const bool video = fl_value_get_int(fl_value_lookup_string(args,"kind")) == 1;
    // Deliver video completions ahead of ordinary pipe and audio callbacks.
    // Keep the registrar call on the platform thread, without a frame timer.
    if (video) g_task_set_priority(task, G_PRIORITY_HIGH);
    const char* key = video ? "video-lane" : "audio-lane";
    auto* pool = static_cast<GThreadPool*>(g_object_get_data(G_OBJECT(t), key));
    if (!pool) {
      pool = g_thread_pool_new([](gpointer job, gpointer) {
        auto* task = G_TASK(job);
        auto* w = static_cast<Work*>(g_task_get_task_data(task));
        auto* args = fl_method_call_get_args(w->call);
        auto* data = fl_value_lookup_string(args, "bytes");
        auto* bytes = fl_value_get_uint8_list(data);
        int n = fl_value_get_length(data);
        FlValue* value = nullptr;
        if (fl_value_get_int(fl_value_lookup_string(args, "kind")) == 1)
          value = w->texture->media->Video(bytes, n);
        else w->texture->media->Audio(bytes, n);
        g_task_return_pointer(task, value, nullptr);
        g_object_unref(task);
      }, nullptr, 1, FALSE, nullptr);
      if (pool) g_object_set_data_full(G_OBJECT(t), key, pool, [](gpointer lane) {
        g_thread_pool_free(static_cast<GThreadPool*>(lane), FALSE, FALSE);
      });
    }
    if (pool) {
      g_thread_pool_push(pool, task, nullptr);
      return true;
    }
    g_task_return_pointer(task, nullptr, nullptr);
    g_object_unref(task);
  }
  return true;
}

#include "detached_window.h"
