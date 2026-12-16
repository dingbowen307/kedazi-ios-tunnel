// Package frpios exposes frpc to iOS. gomobile bind turns it into Frpios.xcframework.
package frpios

import (
	"context"
	"fmt"
	"sync"
	"time"

	"github.com/fatedier/frp/client"
	v1 "github.com/fatedier/frp/pkg/config/v1"
	"github.com/fatedier/frp/pkg/config/v1/validation"
	"github.com/fatedier/frp/pkg/util/log"
)

var (
	mu     sync.Mutex
	cancel context.CancelFunc
	done   chan struct{}
)

// Start launches frpc in-process. Empty return means success.
func Start(serverAddr string, serverPort int, token string, remotePort int) string {
	mu.Lock()
	defer mu.Unlock()
	if cancel != nil {
		return ""
	}
	cfg := &v1.ClientCommonConfig{}
	cfg.ServerAddr = serverAddr
	cfg.ServerPort = serverPort
	cfg.Auth.Method = "token"
	cfg.Auth.Token = token
	cfg.LoginFailExit = boolPtr(false)
	cfg.Log.Level = "info"
	cfg.Log.To = "console"
	cfg.Transport.Protocol = "tcp"
	cfg.Complete()
	proxy := &v1.TCPProxyConfig{}
	proxy.Name = fmt.Sprintf("phone-ios-%d", remotePort)
	proxy.Type = "tcp"
	proxy.RemotePort = remotePort
	socks := &v1.Socks5PluginOptions{}
	socks.Type = "socks5"
	proxy.Plugin = v1.TypedClientPluginOptions{Type: "socks5", ClientPluginOptions: socks}
	proxy.Complete("")
	proxyCfgs := []v1.ProxyConfigurer{proxy}
	if _, err := validation.ValidateAllClientConfig(cfg, proxyCfgs, nil); err != nil {
		return err.Error()
	}
	log.InitLogger("console", "info", 3, true)
	svc, err := client.NewService(client.ServiceOptions{
		Common:     cfg,
		ProxyCfgs:  proxyCfgs,
		VisitorCfgs: nil,
	})
	if err != nil {
		return err.Error()
	}
	ctx, c := context.WithCancel(context.Background())
	cancel = c
	done = make(chan struct{})
	go func() {
		defer close(done)
		_ = svc.Run(ctx)
	}()
	return ""
}

// Stop terminates the tunnel.
func Stop() {
	mu.Lock()
	c := cancel
	cancel = nil
	d := done
	done = nil
	mu.Unlock()
	if c != nil {
		c()
		select {
		case <-d:
		case <-time.After(3 * time.Second):
		}
	}
}

// Status returns "running" or "stopped".
func Status() string {
	mu.Lock()
	defer mu.Unlock()
	if cancel != nil {
		return "running"
	}
	return "stopped"
}

func boolPtr(b bool) *bool { return &b }
