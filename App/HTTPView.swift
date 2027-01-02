// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import SwiftUI
import WebKit
import AppKit
import CryptoKit
import MRNGCore

/// Certificates the user has chosen to trust for a host despite the system rejecting them.
///
/// Same bargain as the SSH side of the app (`StrictHostKeyChecking=accept-new`): the first
/// sight of a certificate is a decision the user makes once, and every visit afterwards is
/// checked against it. A LAN box with a self-signed certificate stays usable, while a
/// certificate that changes underneath you stops being silent.
enum TrustedCertificates {
    private static let key = "trustedCertificates"

    private static var all: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }

    static func fingerprint(for host: String) -> String? { all[host.lowercased()] }

    static func trust(host: String, fingerprint: String) {
        var d = all
        d[host.lowercased()] = fingerprint
        all = d
    }

    /// SHA-256 of the leaf certificate in DER form — what every other tool shows as "the
    /// fingerprint", so the value in the dialog can be compared against openssl or a browser.
    static func fingerprint(of trust: SecTrust) -> String? {
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = chain.first else { return nil }
        let der = SecCertificateCopyData(leaf) as Data
        return SHA256.hash(data: der).map { String(format: "%02X", $0) }.joined(separator: ":")
    }
}

/// WKWebView for one connection: it knows which host that connection is for, and treats
/// everything else on the page as somebody else's business.
final class HTTPSWebView: WKWebView, WKNavigationDelegate {
    var autofillUser: String = ""
    var autofillPass: String = ""
    /// The hostname from confCons.xml. Credentials go to this host and nowhere else.
    var expectedHost: String = ""
    /// The certificate turned down for the page being opened. WebKit tries once more by itself, and
    /// the same question came back as soon as it was answered.
    private var refusedFingerprint: String?
    /// Opened once this view is in its window. A server nearby can answer sooner than that, and the
    /// question about its certificate had no window to be a sheet of: it came up in the middle of
    /// the screen, in the way of every window.
    var firstPage: URL?
    /// The question while it is up. It goes with the tab, like those of RDP and VNC.
    private weak var trustAlert: NSAlert?
    private var stopped = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, let url = firstPage else { return }
        firstPage = nil
        load(URLRequest(url: url))
    }

    /// The tab was closed: nothing more is asked or trusted.
    func stop() {
        stopped = true
        stopLoading()
        guard let sheet = trustAlert?.window, let parent = sheet.sheetParent else { return }
        parent.endSheet(sheet, returnCode: .cancel)
    }

    private func isExpected(_ host: String) -> Bool {
        !expectedHost.isEmpty && host.caseInsensitiveCompare(expectedHost) == .orderedSame
    }

    func webView(_ webView: WKWebView,
                 didReceive challenge: URLAuthenticationChallenge,
                 completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace

        if space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           let trust = space.serverTrust {
            // Anything that is not the connection's own host (a CDN, an OAuth provider, an
            // embedded frame) gets ordinary system validation. The self-signed exception is
            // for the box you deliberately opened, not for the whole internet behind it.
            guard isExpected(space.host) else {
                completionHandler(.performDefaultHandling, nil)
                return
            }
            if SecTrustEvaluateWithError(trust, nil) {
                completionHandler(.performDefaultHandling, nil)
                return
            }
            guard let fingerprint = TrustedCertificates.fingerprint(of: trust) else {
                completionHandler(.cancelAuthenticationChallenge, nil)
                return
            }
            if TrustedCertificates.fingerprint(for: space.host) == fingerprint {
                completionHandler(.useCredential, URLCredential(trust: trust))
                return
            }
            guard refusedFingerprint != fingerprint, !stopped, let window else {
                completionHandler(.cancelAuthenticationChallenge, nil)
                return
            }
            askAboutCertificate(in: window, host: space.host, fingerprint: fingerprint) { [weak self] accepted in
                if accepted {
                    TrustedCertificates.trust(host: space.host, fingerprint: fingerprint)
                    completionHandler(.useCredential, URLCredential(trust: trust))
                } else {
                    self?.refusedFingerprint = fingerprint
                    completionHandler(.cancelAuthenticationChallenge, nil)
                }
            }
            return
        }

        // HTTP Basic / Digest / NTLM -> the node's credentials, but only to the node's host.
        // A redirect to somewhere else does not inherit them.
        if challenge.previousFailureCount == 0,
           !autofillUser.isEmpty,
           isExpected(space.host),
           (space.authenticationMethod == NSURLAuthenticationMethodHTTPBasic
            || space.authenticationMethod == NSURLAuthenticationMethodHTTPDigest
            || space.authenticationMethod == NSURLAuthenticationMethodNTLM) {
            let cred = URLCredential(user: autofillUser, password: autofillPass, persistence: .forSession)
            completionHandler(.useCredential, cred)
            return
        }
        completionHandler(.performDefaultHandling, nil)
    }

    /// Out of what WebKit offers, an old device may pick encryption that WebKit calls deprecated:
    /// an iLO 4 can take triple DES. Unanswered, the question is a no, and the tab stays white
    /// without a word. The connection's own host may, as it may use plain HTTP, and its certificate
    /// is asked about all the same; nobody else on the page may.
    func webView(_ webView: WKWebView, authenticationChallenge challenge: URLAuthenticationChallenge,
                 shouldAllowDeprecatedTLS decisionHandler: @escaping (Bool) -> Void) {
        decisionHandler(isExpected(challenge.protectionSpace.host))
    }

    /// The answer arrives once, on the main thread, and the caller resumes the challenge with it.
    private func askAboutCertificate(in window: NSWindow, host: String, fingerprint: String,
                                     decision: @escaping (Bool) -> Void) {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = String(format: t("Cert.Title"), host)
        alert.informativeText = String(format: t("Cert.Body"), fingerprint)
        alert.addButton(withTitle: t("Delete.Cancel"))
        alert.addButton(withTitle: t("Cert.Trust"))
        alert.cancelWithFirstButton()
        trustAlert = alert
        alert.beginSheetModal(for: window) { [weak self] response in
            decision(response == .alertSecondButtonReturn && self?.stopped == false)
        }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        refusedFingerprint = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // Only fill in a form on the host this connection is for. Without this a redirect —
        // or any later navigation — got the connection's username and password typed into
        // whatever login form it happened to show.
        guard let host = webView.url?.host, isExpected(host) else { return }
        injectAutofill()
    }

    /// Detects the first <input type="password"> and the nearest user field, in the page or in
    /// a frame of the same server; fills the values and dispatches input/change events so JS
    /// frameworks (React/Vue) "see" the change. Does NOT auto-submit.
    private func injectAutofill() {
        guard !autofillUser.isEmpty || !autofillPass.isEmpty else { return }
        let u = jsString(autofillUser)
        let p = jsString(autofillPass)
        let hasUser = autofillUser.isEmpty ? "false" : "true"
        let hasPass = autofillPass.isEmpty ? "false" : "true"
        let js = """
        (function(){
          if (window.__mrngAutofillInstalled) return;
          window.__mrngAutofillInstalled = true;
          var USER = \(u), PASS = \(p);
          var hasUser = \(hasUser), hasPass = \(hasPass);
          var filledPw = false, filledUser = false, followed = false;
          var iv = null, attempts = 0, maxAttempts = 60; // ~18s at 300ms

          // A frame from anywhere but this page's own server, even one that lets this page look
          // inside, is not the connection's and gets nothing.
          function own(d){
            return d && d.defaultView && d.defaultView.origin === window.origin;
          }
          // The page and its own frames: iLO has its sign-in form in one.
          function documents(){
            var docs = [document];
            for (var i = 0; i < docs.length; i++) {
              var frames = docs[i].querySelectorAll('iframe, frame');
              for (var j = 0; j < frames.length; j++) {
                if (own(frames[j].contentDocument)) docs.push(frames[j].contentDocument);
              }
            }
            return docs;
          }
          function visible(el){
            if (!el) return false;
            if (el.disabled || el.readOnly) return false;
            if (el.offsetParent === null && el.type !== 'hidden') {
              // some inputs are position:fixed -> offsetParent is null but they are visible
              var r = el.getBoundingClientRect();
              if (r.width === 0 || r.height === 0) return false;
            }
            return true;
          }
          function setVal(el, v){
            if (!el) return;
            try {
              var proto = Object.getPrototypeOf(el);
              var setter = Object.getOwnPropertyDescriptor(proto, 'value');
              if (setter && setter.set) setter.set.call(el, v); else el.value = v;
            } catch(e){ el.value = v; }
            var own = el.ownerDocument.defaultView;
            el.dispatchEvent(new own.Event('input', {bubbles:true}));
            el.dispatchEvent(new own.Event('change', {bubbles:true}));
            el.dispatchEvent(new own.KeyboardEvent('keyup', {bubbles:true}));
          }
          function findUserField(pw){
            // Strategy 1: visible input before pw (in the form, or in its document)
            var scope = pw.form || pw.ownerDocument;
            var inputs = Array.prototype.slice.call(scope.querySelectorAll('input'));
            var before = null;
            for (var i = 0; i < inputs.length; i++) {
              if (inputs[i] === pw) break;
              var t = (inputs[i].type || 'text').toLowerCase();
              if (t === 'password' || t === 'hidden' || t === 'submit' || t === 'button' || t === 'checkbox' || t === 'radio') continue;
              if (visible(inputs[i])) before = inputs[i];
            }
            if (before) return before;
            // Strategy 2: visible input AFTER pw (rare, but it happens)
            var idx = inputs.indexOf(pw);
            for (var j = idx + 1; j < inputs.length; j++) {
              var t2 = (inputs[j].type || 'text').toLowerCase();
              if (t2 === 'password' || t2 === 'hidden' || t2 === 'submit' || t2 === 'button' || t2 === 'checkbox' || t2 === 'radio') continue;
              if (visible(inputs[j])) return inputs[j];
            }
            // Strategy 3: match by attributes (name/id/autocomplete/placeholder)
            var hints = ['username','user','login','email','account','userid','uid'];
            for (var k = 0; k < inputs.length; k++) {
              var el = inputs[k];
              if (!visible(el)) continue;
              var attrs = ((el.name||'')+' '+(el.id||'')+' '+(el.autocomplete||'')+' '+(el.placeholder||'')).toLowerCase();
              for (var h = 0; h < hints.length; h++) {
                if (attrs.indexOf(hints[h]) >= 0) return el;
              }
            }
            return null;
          }
          function tryFill(only){
            var pw = null, docs = only ? [only] : documents();
            for (var d = 0; d < docs.length && !pw; d++) {
              var allPw = docs[d].querySelectorAll('input[type="password"]');
              for (var i = 0; i < allPw.length; i++) { if (visible(allPw[i])) { pw = allPw[i]; break; } }
            }
            if (!pw) return false;
            if (hasPass && !filledPw) { setVal(pw, PASS); filledPw = true; }
            if (hasUser && !filledUser) {
              var uf = findUserField(pw);
              if (uf) { setVal(uf, USER); filledUser = true; }
            }
            if (!filledPw || (hasUser && !filledUser)) return false;
            if (pw.ownerDocument !== document && !followed) { followed = true; follow(pw.ownerDocument); }
            return true;
          }
          // When a session ends, iLO brings its sign-in page back in the frame and never loads the
          // page around it again. That page alone, loaded anew in that frame, is filled in again.
          function follow(filled){
            var frame = filled.defaultView.frameElement, path = filled.location.pathname;
            frame.addEventListener('load', function(){
              var back = frame.contentDocument;
              if (back === filled || !own(back) || back.location.pathname !== path) return;
              filledPw = filledUser = false;
              look(back);
            });
          }
          // Keeps looking for a while, also for a form that turns up in a frame: the observer below
          // sees the page alone.
          function look(only){
            clearInterval(iv);
            if (tryFill(only)) return true;
            attempts = 0;
            iv = setInterval(function(){
              attempts++;
              if (tryFill(only) || attempts >= maxAttempts) clearInterval(iv);
            }, 300);
            return false;
          }
          if (look()) return;
          // MutationObserver for SPAs that mount the form lazily
          try {
            var mo = new MutationObserver(function(){ if (tryFill()) mo.disconnect(); });
            mo.observe(document.documentElement, {childList:true, subtree:true});
            setTimeout(function(){ mo.disconnect(); }, 20000);
          } catch(e){}
        })();
        """
        evaluateJavaScript(js, completionHandler: nil)
    }

    private func jsString(_ s: String) -> String {
        // JSON-encode so quotes, backslashes and unicode are properly escaped.
        if let data = try? JSONSerialization.data(withJSONObject: [s], options: []),
           let str = String(data: data, encoding: .utf8) {
            // [\"...\"] -> \"...\"
            let trimmed = str.dropFirst().dropLast()
            return String(trimmed)
        }
        return "\"\""
    }
}

extension HTTPSWebView: SessionPreviewing {
    /// WebKit draws a page only on request and answers later: there is none to show at once.
    func previewImage() -> CGImage? { nil }
}

struct HTTPContainer: NSViewRepresentable {
    let session: Session
    let isActive: Bool

    func makeNSView(context: Context) -> HTTPSWebView {
        let config = WKWebViewConfiguration()
        let webView = HTTPSWebView(frame: .zero, configuration: config)
        SessionViews.shared.register(session.id, webView)
        webView.autofillUser = session.username
        webView.autofillPass = session.password
        webView.expectedHost = session.node.hostname
        webView.navigationDelegate = webView
        webView.firstPage = Self.url(for: session.node)
        return webView
    }

    func updateNSView(_ nsView: HTTPSWebView, context: Context) {
        // Pick up credentials if they changed in the editor while the tab was open.
        nsView.autofillUser = session.username
        nsView.autofillPass = session.password
        nsView.expectedHost = session.node.hostname
        if isActive { WindowKeyboard.offer(to: nsView) } else { WindowKeyboard.takeBack(from: nsView) }
    }

    static func dismantleNSView(_ nsView: HTTPSWebView, coordinator: ()) {
        nsView.stop()
    }

    static func url(for node: MRNGNode) -> URL? {
        let scheme = node.protocolType.lowercased() // "http" or "https"
        let host = node.hostname
        guard !host.isEmpty else { return nil }
        let defaultPort = (scheme == "https") ? 443 : 80
        var s = "\(scheme)://\(host)"
        if node.port != defaultPort { s += ":\(node.port)" }
        return URL(string: s)
    }
}
