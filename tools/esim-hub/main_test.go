package main

import (
	"bytes"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"
)

func TestWebhookAndOTPWaiter(t *testing.T) {
	tmpState := filepath.Join(t.TempDir(), "state.json")
	hub := NewHubServer(tmpState)
	hub.config.AutoCopyOTP = false
	hub.config.DesktopNotify = false
	handler := hub.routes()

	// 1. Start a long-polling OTP waiter in background
	otpDone := make(chan string, 1)
	go func() {
		req := httptest.NewRequest(http.MethodGet, "/api/local/otp/latest?wait=5&onlyNew=1&sender=Google", nil)
		w := httptest.NewRecorder()
		handler.ServeHTTP(w, req)
		var resp struct {
			OK  bool   `json:"ok"`
			OTP string `json:"otp"`
		}
		_ = json.Unmarshal(w.Body.Bytes(), &resp)
		otpDone <- resp.OTP
	}()

	time.Sleep(80 * time.Millisecond)

	// 2. Queue a reverse bot command while phone is offline
	botReq := httptest.NewRequest(http.MethodPost, "/api/local/bot", bytes.NewBufferString(`{"text":"/status"}`))
	botW := httptest.NewRecorder()
	handler.ServeHTTP(botW, botReq)

	// 3. Post an incoming SMS webhook from the phone
	smsPayload := `{"event":"sms.received","sender":"Google","body":"Your Google verification code is 948271.","carrierName":"Club Sim","slotIndex":1}`
	whReq := httptest.NewRequest(http.MethodPost, "/webhook", bytes.NewBufferString(smsPayload))
	whW := httptest.NewRecorder()
	handler.ServeHTTP(whW, whReq)
	if whW.Code != http.StatusOK {
		t.Fatalf("unexpected webhook status: %d", whW.Code)
	}

	var whResp struct {
		OK              bool             `json:"ok"`
		PendingCommands []PendingCommand `json:"pendingCommands"`
	}
	if err := json.Unmarshal(whW.Body.Bytes(), &whResp); err != nil {
		t.Fatalf("unmarshal webhook response: %v", err)
	}
	if len(whResp.PendingCommands) != 1 || whResp.PendingCommands[0].Text != "/status" {
		t.Fatalf("expected queued /status command in webhook response, got %+v", whResp.PendingCommands)
	}

	select {
	case gotOTP := <-otpDone:
		if gotOTP != "948271" {
			t.Fatalf("expected OTP 948271, got %q", gotOTP)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("timed out waiting for long-polling OTP")
	}

	// The saver runs in the background; give it a beat so TempDir cleanup does
	// not race a state write.
	time.Sleep(300 * time.Millisecond)
}

func TestParseLPACode(t *testing.T) {
	p := parseLPACode("LPA:1$rsp.truphone.com$QRF-SPEEDTEST")
	if !p.Valid || p.SMDPAddress != "rsp.truphone.com" || p.MatchingID != "QRF-SPEEDTEST" {
		t.Fatalf("unexpected parsed LPA: %+v", p)
	}
}

func TestReaderSwitchingProxyAndBotRESTFallback(t *testing.T) {
	var mu sync.Mutex
	selectedID := "TM Slot 1|telephony:0:0"

	mockPhone := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		cur := selectedID
		mu.Unlock()

		switch {
		case r.Method == http.MethodGet && r.URL.Path == "/api/v1/readers":
			writeJSON(w, http.StatusOK, map[string]any{
				"readers": []map[string]any{
					{"id": "TM Slot 1|telephony:0:0", "name": "TM Slot 1", "selected": cur == "TM Slot 1|telephony:0:0"},
					{"id": "TM Slot 2|telephony:1:0", "name": "TM Slot 2", "selected": cur == "TM Slot 2|telephony:1:0"},
				},
			})
		case r.Method == http.MethodPost && r.URL.Path == "/api/v1/reader":
			var body struct {
				Reader string `json:"reader"`
			}
			_ = json.NewDecoder(r.Body).Decode(&body)
			if body.Reader != "TM Slot 1|telephony:0:0" && body.Reader != "TM Slot 2|telephony:1:0" {
				writeJSON(w, http.StatusConflict, map[string]any{"error": "reader_not_found"})
				return
			}
			mu.Lock()
			selectedID = body.Reader
			mu.Unlock()
			name := "TM Slot 1"
			if strings.Contains(body.Reader, "Slot 2") {
				name = "TM Slot 2"
			}
			writeJSON(w, http.StatusOK, map[string]any{
				"state": "reader_selected",
				"id":    body.Reader,
				"name":  name,
			})
		case r.Method == http.MethodPost && r.URL.Path == "/api/v1/bot":
			// Simulate older APK without /api/v1/bot to exercise executeBotCommandViaREST.
			writeJSON(w, http.StatusNotFound, map[string]any{"error": "not_found"})
		default:
			writeJSON(w, http.StatusNotFound, map[string]any{"error": "not_found"})
		}
	}))
	defer mockPhone.Close()

	hub := NewHubServer(filepath.Join(t.TempDir(), "state.json"))
	hub.config.PhoneGatewayURL = mockPhone.URL
	hub.config.AutoCopyOTP = false
	hub.config.DesktopNotify = false
	handler := hub.routes()

	// 1. Proxy GET /api/phone/readers returns both TM slots
	req := httptest.NewRequest(http.MethodGet, "/api/phone/readers", nil)
	rec := httptest.NewRecorder()
	handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("GET /api/phone/readers status=%d body=%s", rec.Code, rec.Body.String())
	}
	if !strings.Contains(rec.Body.String(), "TM Slot 1") || !strings.Contains(rec.Body.String(), "TM Slot 2") {
		t.Fatalf("expected both TM slots in proxy response, got %s", rec.Body.String())
	}

	// 2. REST fallback for /readers lists TM slots with switch button for Slot 2
	botListReq := httptest.NewRequest(http.MethodPost, "/api/local/bot", bytes.NewBufferString(`{"text":"/readers"}`))
	botListRec := httptest.NewRecorder()
	handler.ServeHTTP(botListRec, botListReq)
	if botListRec.Code != http.StatusOK {
		t.Fatalf("POST /api/local/bot /readers status=%d", botListRec.Code)
	}
	var listResp struct {
		OK    bool      `json:"ok"`
		Mode  string    `json:"mode"`
		Reply ChatEntry `json:"reply"`
	}
	if err := json.Unmarshal(botListRec.Body.Bytes(), &listResp); err != nil {
		t.Fatalf("unmarshal /readers response: %v", err)
	}
	if !listResp.OK || listResp.Mode != "rest_fallback" {
		t.Fatalf("expected ok rest_fallback, got %+v", listResp)
	}
	if !strings.Contains(listResp.Reply.Text, "TM Slot 1") || !strings.Contains(listResp.Reply.Text, "TM Slot 2") {
		t.Fatalf("expected both TM slots in bot text, got %q", listResp.Reply.Text)
	}

	// 3. REST fallback for reader: callback switches to TM Slot 2
	botSwReq := httptest.NewRequest(http.MethodPost, "/api/local/bot", bytes.NewBufferString(`{"callbackData":"reader:TM Slot 2|telephony:1:0"}`))
	botSwRec := httptest.NewRecorder()
	handler.ServeHTTP(botSwRec, botSwReq)
	if botSwRec.Code != http.StatusOK {
		t.Fatalf("POST /api/local/bot reader callback status=%d", botSwRec.Code)
	}
	mu.Lock()
	afterSwitch := selectedID
	mu.Unlock()
	if afterSwitch != "TM Slot 2|telephony:1:0" {
		t.Fatalf("expected selectedID to switch to TM Slot 2, got %q", afterSwitch)
	}

	// 4. Embedded web console contains one-click slot switcher containers and modal fixes
	pageReq := httptest.NewRequest(http.MethodGet, "/", nil)
	pageRec := httptest.NewRecorder()
	handler.ServeHTTP(pageRec, pageReq)
	if pageRec.Code != http.StatusOK {
		t.Fatalf("GET / status=%d", pageRec.Code)
	}
	html := pageRec.Body.String()
	for _, needle := range []string{"id=\"ovReaderPills\"", "id=\"esimReaderPills\"", "id=\"readerBarCard\"", "async function switchReader(", "isReaderSelected("} {
		if !strings.Contains(html, needle) {
			t.Fatalf("embedded index.html missing %s", needle)
		}
	}

	time.Sleep(300 * time.Millisecond)
}
