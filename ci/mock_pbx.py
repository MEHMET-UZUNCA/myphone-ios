#!/usr/bin/env python3
"""Tiny fake PBX used by automated tests only: SIP registrar + answers calls (UDP 1453), and company directory (HTTP 80)."""
import hashlib, hmac, json, re, socket, sys, threading, time
from http.server import BaseHTTPRequestHandler, HTTPServer

USER, PASSWORD, REALM, NONCE = "201", "test-only", "asterisk", "0123456789abcdef"
CONTACTS = [
    ("201", "Test Kullanıcı", "Otel", "Bilgi İşlem"), ("210", "Ayşe Yılmaz", "Otel", "Resepsiyon"),
    ("211", "Çağrı Demir", "Otel", "Resepsiyon"), ("220", "Fatma Kaya", "Otel", "Kat Hizmetleri"),
    ("301", "Mehmet Şahin", "Casino", "Kasa"), ("302", "İpek Aydın", "Casino", "Kasa"), ("310", "Umut Çelik", "Casino", "Güvenlik"),
]
PHOTO = open(__file__.replace("mock_pbx.py", "photo.jpg"), "rb").read()
MORE = {"210": {"mobile": "+90 532 000 00 10", "email": "ayse@example.com", "photo": hashlib.md5(PHOTO).hexdigest()[:12]}}


def print(*args, flush=True):
    # In one go, as several threads do it
    sys.stdout.write(" ".join(map(str, args)) + time.strftime("  %T\n"))
    sys.stdout.flush()


md5 = lambda s: hashlib.md5(s.encode()).hexdigest()


class Directory(BaseHTTPRequestHandler):
    def do_GET(self):
        ext, ts = self.headers.get("X-MyPhone-Extension", ""), self.headers.get("X-MyPhone-Time", "0")
        page, _, number = self.path.partition("?number=")
        message = f"photo:{ext}:{ts}:{number}" if number else f"{ext}:{ts}"
        good = hmac.new(PASSWORD.encode(), message.encode(), hashlib.sha256).hexdigest()
        ok = ext == USER and abs(time.time() - int(ts)) < 300 and hmac.compare_digest(good, self.headers.get("X-MyPhone-Signature", ""))
        ok = ok and page == "/myphone/" + ("photo.php" if number else "directory.php") and number in ("", "210")
        body = json.dumps({"contacts": [{**dict(zip(("extension", "name", "company", "department"), c)), "mobile": "", "email": "", "photo": "", **MORE.get(c[0], {})} for c in CONTACTS]} if ok else {}).encode()
        if ok and number:
            body = PHOTO
        self.send_response(200 if ok else 403)
        self.send_header("Content-Type", "image/jpeg" if ok and number else "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)
        print("PHOTO" if number else "DIRECTORY", "OK" if ok else "REFUSED", flush=True)

    def do_POST(self):
        body = self.rfile.read(int(self.headers.get("Content-Length", 0))).decode()
        form = dict(p.partition("=")[::2] for p in body.split("&"))
        ext, ts = self.headers.get("X-MyPhone-Extension", ""), self.headers.get("X-MyPhone-Time", "0")
        good = hmac.new(PASSWORD.encode(), f"push:{ext}:{ts}:{form.get('environment')}:{form.get('token')}".encode(), hashlib.sha256).hexdigest()
        ok = self.path == "/myphone/push-token.php" and ext == USER and hmac.compare_digest(good, self.headers.get("X-MyPhone-Signature", ""))
        self.send_response(200 if ok else 401)
        self.send_header("Content-Length", "2")
        self.end_headers()
        self.wfile.write(b"{}")
        print("TOKEN", "OK" if ok else "REFUSED", form.get("environment"), form.get("token", "")[:8], flush=True)

    def log_message(self, *a):
        pass


def sip(port=1453):
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.bind(("0.0.0.0", port))
    rtp = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    rtp.bind(("0.0.0.0", 0))

    received = [0]

    def echo():
        while True:
            d, a = rtp.recvfrom(2048)
            received[0] += 1
            rtp.sendto(d, a)
    threading.Thread(target=echo, daemon=True).start()

    contact = [None]

    def call_back():
        (uri, target) = contact[0]
        body = "\r\n".join(["v=0", "o=mock 2 2 IN IP4 127.0.0.1", "s=mock", "c=IN IP4 127.0.0.1", "t=0 0", f"m=audio {rtp.getsockname()[1]} RTP/AVP 0", "a=rtpmap:0 PCMU/8000", ""])
        s.sendto("\r\n".join([f"INVITE {uri} SIP/2.0", f"Via: SIP/2.0/UDP 127.0.0.1:{port};branch=z9hG4bKback;rport", "Max-Forwards: 70",
                               'From: "Resepsiyon" <sip:210@127.0.0.1>;tag=back', f"To: <sip:{USER}@sip.rockshotel.com>", "Call-ID: back-1", "CSeq: 1 INVITE",
                               f"Contact: <sip:127.0.0.1:{port}>", "Content-Type: application/sdp", f"Content-Length: {len(body)}", "", body]).encode(), target)
        print("SIP calling back", flush=True)
        threading.Timer(12, lambda: s.sendto("\r\n".join([
            f"CANCEL {uri} SIP/2.0", f"Via: SIP/2.0/UDP 127.0.0.1:{port};branch=z9hG4bKback;rport", "Max-Forwards: 70",
            'From: "Resepsiyon" <sip:210@127.0.0.1>;tag=back', f"To: <sip:{USER}@sip.rockshotel.com>", "Call-ID: back-1", "CSeq: 1 CANCEL",
            "Content-Length: 0", "", ""]).encode(), target)).start()

    # What MyPhone module does on the real PBX: the app has registered again with the id of the call (;mp=<id>), which is sent to it.
    # Last digit of the id: 9 never sends the call (caller has hung up), 5 sends it 4 seconds later
    woken = {}

    def wake(call, uri, target):
        print("WAKE", call, "registered", flush=True)
        if call.endswith("9"):
            return
        time.sleep(4 if call.endswith("5") else 0.2)
        body = "\r\n".join(["v=0", "o=mock 3 3 IN IP4 127.0.0.1", "s=mock", "c=IN IP4 127.0.0.1", "t=0 0", f"m=audio {rtp.getsockname()[1]} RTP/AVP 0", "a=rtpmap:0 PCMU/8000", ""])
        s.sendto("\r\n".join([f"INVITE {uri} SIP/2.0", f"Via: SIP/2.0/UDP 127.0.0.1:{port};branch=z9hG4bKwake{call};rport", "Max-Forwards: 70",
                               f'From: "Ayşe Yılmaz" <sip:210@127.0.0.1>;tag=wake', f"To: <sip:{USER}@sip.rockshotel.com>", f"Call-ID: wake-{call}", "CSeq: 1 INVITE",
                               f"X-MyPhone-Call: {call}", f"Contact: <sip:127.0.0.1:{port}>", "Content-Type: application/sdp", f"Content-Length: {len(body.encode())}", "", body]).encode(), target)

    def answered(call, uri, target, to):
        before = received[0]
        start = time.time()
        # More than a second of audio. Simulators sometimes need 10 seconds to open the audio device, when the computer is busy
        while received[0] - before <= 50 and time.time() - start < 30:
            time.sleep(0.1)
        print("WAKE", call, "RTP", f"received after {time.time() - start:.1f} s" if received[0] - before > 50 else f"MISSING ({received[0] - before})", flush=True)
        s.sendto((f"BYE {uri} SIP/2.0\r\nVia: SIP/2.0/UDP 127.0.0.1:{port};branch=z9hG4bKbye{call};rport\r\nMax-Forwards: 70\r\n"
                  f"From: <sip:210@127.0.0.1>;tag=wake\r\nTo: {to}\r\nCall-ID: wake-{call}\r\nCSeq: 2 BYE\r\nContent-Length: 0\r\n\r\n").encode(), target)

    def on_wake_reply(first, text, addr):
        call = re.search(r"wake-(\d+)", text)[1]
        print("WAKE", call, "<-", first, flush=True)
        if first.startswith("SIP/2.0 1") or " BYE" in re.search(r"(?im)^CSeq.*$", text)[0]:
            return
        to = re.search(r"(?im)^(?:To|t)\s*: (.*?)\r$", text)[1]
        ok = first.startswith("SIP/2.0 200")
        contact_ = re.search(r"(?im)^(?:Contact|m)\s*:.*?<(.*?)>", text)
        uri = contact_[1] if contact_ else woken[call][0]
        branch = f"z9hG4bKack{call}" if ok else f"z9hG4bKwake{call}"
        s.sendto((f"ACK {uri} SIP/2.0\r\nVia: SIP/2.0/UDP 127.0.0.1:{port};branch={branch};rport\r\nMax-Forwards: 70\r\n"
                  f"From: <sip:210@127.0.0.1>;tag=wake\r\nTo: {to}\r\nCall-ID: wake-{call}\r\nCSeq: 1 ACK\r\nContent-Length: 0\r\n\r\n").encode(), addr)
        if ok and not woken[call][2]:
            woken[call][2] = True
            threading.Thread(target=answered, args=(call, uri, addr, to), daemon=True).start()

    while True:
        data, addr = s.recvfrom(65535)
        text = data.decode("utf-8", "replace")
        first = text.split("\r\n", 1)[0]
        method = first.split(" ")[0]
        if method.startswith("SIP/") and "wake-" in text:
            on_wake_reply(first, text, addr)
            continue
        if method.startswith("SIP/") and "back-1" in text and "CANCEL" in text:
            continue
        if method.startswith("SIP/") and "back-1" in text:
            print("SIP call back <-", first, flush=True)
            if not first.startswith("SIP/2.0 1"):
                to = re.search(r"(?im)^(?:To|t)\s*: (.*?)\r$", text)[1]
                s.sendto((f"ACK {contact[0][0]} SIP/2.0\r\nVia: SIP/2.0/UDP 127.0.0.1:{port};branch=z9hG4bKback;rport\r\nMax-Forwards: 70\r\n"
                          f'From: "Resepsiyon" <sip:210@127.0.0.1>;tag=back\r\nTo: {to}\r\nCall-ID: back-1\r\nCSeq: 1 ACK\r\nContent-Length: 0\r\n\r\n').encode(), addr)
        if not text.strip() or method.startswith("SIP/"):
            continue
        get = lambda h: re.findall(rf"(?im)^{h}\s*:\s*(.*?)\r$", text)
        to = (get("To") or get("t"))[0]

        def reply(code, reason, extra=(), body="", tag=True):
            lines = [f"SIP/2.0 {code} {reason}"]
            for i, v in enumerate(get("Via") or get("v")):
                if i == 0:
                    v = re.sub(r";rport(?!=)", f";rport={addr[1]};received={addr[0]}", v)
                lines.append(f"Via: {v}")
            lines += ["From: " + (get("From") or get("f"))[0], "To: " + (to if "tag=" in to or not tag else to + ";tag=mock"),
                      "Call-ID: " + (get("Call-ID") or get("i"))[0], "CSeq: " + get("CSeq")[0], *extra, f"Content-Length: {len(body)}", "", body]
            s.sendto("\r\n".join(lines).encode(), addr)
            print("SIP", method, "->", code, flush=True)

        if method in ("REGISTER", "INVITE"):
            head = "Authorization" if method == "REGISTER" else "Proxy-Authorization"
            auth = dict(re.findall(r'(\w+)="?([^",]+)"?', (get(head) or [""])[0]))
            a1, a2 = md5(f"{USER}:{REALM}:{PASSWORD}"), md5(f"{method}:{auth.get('uri', '')}")
            mid = f"{NONCE}:{auth['nc']}:{auth['cnonce']}:{auth['qop']}" if "qop" in auth else NONCE
            if auth.get("response") != md5(f"{a1}:{mid}:{a2}"):
                code, reason, h = (401, "Unauthorized", "WWW-Authenticate") if method == "REGISTER" else (407, "Proxy Authentication Required", "Proxy-Authenticate")
                reply(code, reason, [f'{h}: Digest realm="{REALM}",nonce="{NONCE}",algorithm=MD5,qop="auth"'])
                continue
        if method == "REGISTER":
            uri = re.search(r"<(.*?)>", (get("Contact") or get("m") or [""])[0])
            if uri:
                contact[0] = (uri[1], addr)
                call = re.search(r";mp=(\d+)", uri[1])
                expired = re.search(r"(?i)expires[=:]\s*0\b", text)
                if call and call[1] not in woken and not expired:
                    woken[call[1]] = [uri[1], addr, False]
                    threading.Thread(target=wake, args=(call[1], uri[1], addr), daemon=True).start()
                if expired:
                    print("SIP unregistered", flush=True)
            reply(200, "OK", [f"Contact: {c}" for c in (get("Contact") or get("m"))] + ["Expires: 300"])
        elif method == "INVITE":
            reply(100, "Trying", tag=False)
            reply(180, "Ringing", ["Contact: <sip:127.0.0.1:1453>"])
            pt = "0"
            sdp = "\r\n".join(["v=0", "o=mock 1 1 IN IP4 127.0.0.1", "s=mock", "c=IN IP4 127.0.0.1", "t=0 0", f"m=audio {rtp.getsockname()[1]} RTP/AVP {pt}", "a=rtpmap:0 PCMU/8000", ""])
            time.sleep(1)
            reply(200, "OK", ["Contact: <sip:127.0.0.1:1453>", "Content-Type: application/sdp"], sdp)
        elif method != "ACK":
            reply(200, "OK")
            if method == "BYE" and contact[0]:
                threading.Timer(6, call_back).start()


if __name__ == "__main__":
    threading.Thread(target=HTTPServer(("0.0.0.0", 80), Directory).serve_forever, daemon=True).start()
    sip()
