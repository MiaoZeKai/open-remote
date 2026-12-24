// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

package signal

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"errors"
	"net/http"
	"time"
)

const displayKeySuffix = "#display"

func mobileDisplayPlatform(platform string) bool {
	return platform == "android" || platform == "ios"
}

func (b *broker) accountDisplayHost(w http.ResponseWriter, r *http.Request) {
	owner, ok := b.config.Accounts.authenticate(r.Header.Get("Authorization"))
	if !ok || owner.Device == "" {
		accountError(w, 401, "请在本机登录后使用无线副屏")
		return
	}
	p, closeConn := b.upgrade(w, r, owner.User)
	if p == nil {
		return
	}
	defer closeConn()
	ctx, stop := context.WithCancel(r.Context())
	defer stop()
	wait, cancel := context.WithTimeout(ctx, 8*time.Second)
	registration, err := expect(wait, p, nil, "register")
	cancel()
	_, profileOK := VideoProfile(registration.Profile)
	if err != nil || registration.Device == nil || registration.Device.ID != owner.Device ||
		!deviceRule.MatchString(registration.Target) || registration.Target == owner.Device || !profileOK {
		p.send(ctx, Message{Kind: "error", Error: "无线副屏登记信息无效"})
		return
	}

	key := owner.User + "/" + owner.Device
	targetKey := owner.User + "/" + registration.Target
	expires := time.Now().Add(consentTTL)
	var nonce [16]byte
	if _, err := rand.Read(nonce[:]); err != nil {
		return
	}
	entry := &liveDevice{owner: owner, requests: make(chan joinRequest, 1), stopPresence: stop}
	b.mu.Lock()
	desktop, mobile := b.devices[key], b.devices[targetKey]
	switch {
	case desktop == nil || desktop.owner.key != owner.key || !b.config.Accounts.alive(owner) ||
		(desktop.device.Platform != "macos" && desktop.device.Platform != "windows"):
		err = errors.New("请在电脑上的 OpenRemote 登录后重试")
	case mobile == nil || mobile.owner.Device != registration.Target || !mobile.displayReady ||
		!b.config.Accounts.alive(mobile.owner):
		err = errors.New("请在手机或平板上打开 OpenRemote 后重试")
	case desktop.lanBusy || mobile.displayHost != nil || b.devices[key+displayKeySuffix] != nil ||
		b.devices[key+hostKeySuffix] != nil && b.devices[key+hostKeySuffix].busy:
		err = errors.New("设备已有会话，请结束后重试")
	default:
		entry.displayTarget = mobile
		entry.invite = DisplayInvitation{ID: hex.EncodeToString(nonce[:]), Host: owner.Device, Name: desktop.device.Name,
			Profile: registration.Profile, Expires: expires.Unix()}
		mobile.displayHost = entry
		b.devices[key+displayKeySuffix] = entry
		b.devicesChangedLocked(owner.User)
	}
	b.mu.Unlock()
	if err != nil {
		p.send(ctx, Message{Kind: "error", Error: err.Error()})
		return
	}
	defer func() {
		b.mu.Lock()
		delete(b.devices, key+displayKeySuffix)
		mobile.displayHost = nil
		b.devicesChangedLocked(owner.User)
		b.mu.Unlock()
		select {
		case abandoned := <-entry.requests:
			close(abandoned.done)
		default:
		}
	}()
	if p.send(ctx, Message{Kind: "ready", Account: true, Expires: expires.Unix()}) != nil {
		return
	}
	select {
	case mobile.displayInvites <- entry.invite:
	case <-ctx.Done():
		return
	default:
		p.send(ctx, Message{Kind: "error", Error: "手机或平板繁忙，请重试"})
		return
	}
	timer := time.NewTimer(time.Until(expires))
	defer timer.Stop()
	select {
	case request := <-entry.requests:
		defer close(request.done)
		request.valid = func() bool { return b.config.Accounts.alive(owner) && b.config.Accounts.alive(mobile.owner) }
		b.pair(ctx, p, request)
	case <-timer.C:
		p.send(ctx, Message{Kind: "error", Error: "无线副屏连接超时"})
	case <-p.done:
	case <-ctx.Done():
	}
}

func (b *broker) selectDisplay(id identity, msg Message, request joinRequest) error {
	b.mu.Lock()
	defer b.mu.Unlock()
	key := id.User + "/"
	host := b.devices[key+msg.Target+displayKeySuffix]
	if !deviceRule.MatchString(msg.Target) || id.Device == "" || msg.Source != id.Device ||
		host == nil || host.busy || host.invite.ID != msg.DisplayID || msg.Profile != host.invite.Profile ||
		time.Now().Unix() >= host.invite.Expires || !b.config.Accounts.alive(host.owner) {
		return errors.New("无线副屏邀请已失效")
	}
	mobile := b.devices[key+id.Device]
	if mobile == nil || mobile != host.displayTarget || mobile.owner.key != id.key || !mobile.displayReady {
		return errors.New("无线副屏邀请不适用于这台设备")
	}
	host.busy = true
	request.account, request.viewerIdentity = true, id
	request.requester = &DeviceLabel{Name: mobile.device.Name, Platform: mobile.device.Platform}
	host.requests <- request
	return nil
}
