package main

import (
	"context"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"tailscale.com/net/netns"
	"tailscale.com/tsnet"
	"tailscale.com/tstest/integration"
	"tailscale.com/tstest/integration/testcontrol"
	"tailscale.com/types/logger"
)

func TestServeTaskManagerAppFixture(t *testing.T) {
	dir := os.Getenv("TM_APP_FIXTURE_DIRECTORY")
	if dir == "" {
		t.Skip("manual iOS simulator fixture")
	}
	netns.SetEnabled(false)
	defer netns.SetEnabled(true)
	t.Setenv("TS_NO_LOGS_NO_SUPPORT", "true")
	control := &testcontrol.Server{DERPMap: integration.RunDERPAndSTUN(t, logger.Discard, "127.0.0.1")}
	control.HTTPTestServer = httptest.NewServer(control)
	defer control.HTTPTestServer.Close()
	ctx, cancel := context.WithTimeout(context.Background(), 25*time.Second)
	defer cancel()
	peer := &tsnet.Server{Dir: t.TempDir(), Hostname: "fixture-peer", ControlURL: control.HTTPTestServer.URL, Ephemeral: true}
	defer peer.Close()
	client := &tsnet.Server{Dir: t.TempDir(), Hostname: "fixture-client", ControlURL: control.HTTPTestServer.URL, Ephemeral: true}
	defer client.Close()
	status, err := peer.Up(ctx)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := client.Up(ctx); err != nil {
		t.Fatal(err)
	}
	var ip string
	for _, a := range status.TailscaleIPs {
		if a.Is4() {
			ip = a.String()
			break
		}
	}
	if ip != "100.64.0.1" {
		t.Fatal("unexpected isolated fixture IP")
	}
	proxy, pass, _, err := client.Loopback()
	if err != nil {
		t.Fatal(err)
	}
	var requests, unexpected atomic.Int64
	routes := http.NewServeMux()
	routes.HandleFunc("/api/health", func(w http.ResponseWriter, r *http.Request) {
		requests.Add(1)
		if r.Header.Get("Authorization") != "Bearer synthetic-route" {
			w.WriteHeader(401)
			return
		}
		w.Header().Set("Content-Type", "application/json")
		io.WriteString(w, `{"ok":true,"knownStatuses":[]}`)
	})
	routes.HandleFunc("/api/claudes/sample/jsonl-stream", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/event-stream")
		io.WriteString(w, "data: first\n\n")
		w.(http.Flusher).Flush()
		time.Sleep(300 * time.Millisecond)
		io.WriteString(w, "data: second\n\n")
	})
	routes.HandleFunc("/download", func(w http.ResponseWriter, r *http.Request) {
		http.ServeContent(w, r, "test.txt", time.Time{}, strings.NewReader("abcdefgh"))
	})
	routes.HandleFunc("/redirect/api/health", func(w http.ResponseWriter, r *http.Request) {
		http.Redirect(w, r, "https://"+ip+":8443/should-not-run", http.StatusTemporaryRedirect)
	})
	routes.HandleFunc("/should-not-run", func(w http.ResponseWriter, r *http.Request) {
		unexpected.Add(1)
		w.WriteHeader(409)
	})
	plain, err := peer.Listen("tcp", ":8081")
	if err != nil {
		t.Fatal(err)
	}
	tls, err := peer.Listen("tcp", ":8443")
	if err != nil {
		t.Fatal(err)
	}
	a := &http.Server{Handler: routes}
	defer a.Close()
	b := &http.Server{Handler: routes}
	defer b.Close()
	go a.Serve(plain)
	go b.ServeTLS(tls, dir+"/server.pem", dir+"/server.key")
	data, err := json.Marshal(map[string]string{"proxy": proxy, "pass": pass, "target": ip, "control": control.HTTPTestServer.URL})
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(dir+"/route.tmp", data, 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.Rename(dir+"/route.tmp", dir+"/route.json"); err != nil {
		t.Fatal(err)
	}
	deadline := time.Now().Add(6 * time.Minute)
	for time.Now().Before(deadline) {
		if _, err := os.Stat(dir + "/stop"); err == nil {
			if unexpected.Load() != 0 {
				t.Error("redirect target was reached")
			}
			t.Logf("local HTTPS/API health requests seen: %d", requests.Load())
			return
		}
		time.Sleep(250 * time.Millisecond)
	}
	t.Fatal("fixture timed out receiving stop")
}
