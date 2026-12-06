import Foundation

enum BrowserScripts {
    /// Desktop Safari User-Agent (matches WKWebView's real WebKit 605.1.15 engine so Google Sign-In works cleanly in Desktop mode)
    static let desktopSafariUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    /// Desktop Chrome User-Agent (macOS Chrome 131)
    static let desktopChromeUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

    /// Mobile Safari User-Agent (so Google Sign-In also works in Mobile mode)
    static let mobileSafariUserAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

    /// Domains where Google blocks spoofed Chrome UAs inside WKWebView
    static func requiresNativeSafariUA(for url: URL?) -> Bool {
        guard let host = url?.host?.lowercased() else { return false }
        return host == "accounts.google.com"
            || host.hasSuffix(".accounts.google.com")
            || host == "accounts.youtube.com"
            || host == "myaccount.google.com"
            || host == "gds.google.com"
    }

    /// Injected at document start: tracks the last focused editable element and its selection range
    /// so native iOS toolbar buttons (Ctrl+A / Ctrl+C / Ctrl+V / Ctrl+X / Ctrl+Z) work seamlessly
    /// even if tapping a SwiftUI button briefly blurs the WKWebView input.
    static let focusTrackerScript = """
    (function() {
        if (window.__chromeDeskInstalled) return;
        window.__chromeDeskInstalled = true;
        window.__cdLastEditable = null;
        window.__cdLastEditableTime = 0;
        window.__cdLastSelStart = null;
        window.__cdLastSelEnd = null;
        window.__cdLastRange = null;

        function isEditable(el) {
            if (!el || el.nodeType !== 1) return false;
            var tag = el.tagName ? el.tagName.toUpperCase() : '';
            if (tag === 'TEXTAREA') return !el.readOnly && !el.disabled;
            if (tag === 'INPUT') {
                var type = (el.type || 'text').toLowerCase();
                var editableTypes = ['text', 'search', 'url', 'tel', 'email', 'password', 'number'];
                return editableTypes.indexOf(type) !== -1 && !el.readOnly && !el.disabled;
            }
            if (el.isContentEditable) return true;
            return false;
        }

        function recordEditable(el) {
            if (!isEditable(el)) return;
            window.__cdLastEditable = el;
            window.__cdLastEditableTime = Date.now();
            try {
                if (typeof el.selectionStart === 'number') {
                    window.__cdLastSelStart = el.selectionStart;
                    window.__cdLastSelEnd = el.selectionEnd;
                }
            } catch (e) {}
        }

        document.addEventListener('focusin', function(e) {
            recordEditable(e.target);
        }, true);

        document.addEventListener('click', function(e) {
            if (isEditable(e.target)) {
                recordEditable(e.target);
            } else if (e.target && e.target.closest && e.target.closest('[contenteditable="true"]')) {
                recordEditable(e.target.closest('[contenteditable="true"]'));
            }
        }, true);

        document.addEventListener('selectionchange', function() {
            var active = document.activeElement;
            if (isEditable(active)) {
                recordEditable(active);
            }
            try {
                var sel = window.getSelection();
                if (sel && sel.rangeCount > 0) {
                    window.__cdLastRange = sel.getRangeAt(0).cloneRange();
                }
            } catch (e) {}
        }, true);

        window.__cdGetTargetEditable = function() {
            var active = document.activeElement;
            if (isEditable(active)) return active;
            if (window.__cdLastEditable && document.contains(window.__cdLastEditable)) {
                // Use last editable if interacted recently (within 60s)
                if (Date.now() - window.__cdLastEditableTime < 60000) {
                    return window.__cdLastEditable;
                }
            }
            return null;
        };
    })();
    """

    /// Ctrl+A: Selects all inside active/focused input/contenteditable, OR selects the entire page body.
    static let selectAllScript = """
    (function() {
        var el = window.__cdGetTargetEditable ? window.__cdGetTargetEditable() : null;
        var active = document.activeElement;
        var useEditable = el && (active === el || (Date.now() - (window.__cdLastEditableTime || 0) < 15000));

        if (useEditable) {
            try {
                el.focus();
                var tag = el.tagName ? el.tagName.toUpperCase() : '';
                if (tag === 'INPUT' || tag === 'TEXTAREA') {
                    var len = (el.value || '').length;
                    el.select();
                    if (typeof el.setSelectionRange === 'function') {
                        el.setSelectionRange(0, len);
                    }
                    window.__cdLastSelStart = 0;
                    window.__cdLastSelEnd = len;
                    return JSON.stringify({ scope: 'input', length: len });
                } else if (el.isContentEditable) {
                    var range = document.createRange();
                    range.selectNodeContents(el);
                    var sel = window.getSelection();
                    sel.removeAllRanges();
                    sel.addRange(range);
                    window.__cdLastRange = range.cloneRange();
                    return JSON.stringify({ scope: 'editor', length: (sel.toString() || '').length });
                }
            } catch (e) {}
        }

        // Select entire page body like desktop Ctrl+A
        try {
            var bodyRange = document.createRange();
            bodyRange.selectNodeContents(document.body);
            var pageSel = window.getSelection();
            pageSel.removeAllRanges();
            pageSel.addRange(bodyRange);
            window.__cdLastRange = bodyRange.cloneRange();
            return JSON.stringify({ scope: 'page', length: (pageSel.toString() || '').length });
        } catch (e) {
            return JSON.stringify({ scope: 'error', length: 0 });
        }
    })();
    """

    /// Ctrl+C: Returns currently selected text (from input/textarea or page selection).
    static let copySelectionScript = """
    (function() {
        try {
            var active = document.activeElement;
            if (active && (active.tagName === 'INPUT' || active.tagName === 'TEXTAREA')) {
                var start = active.selectionStart;
                var end = active.selectionEnd;
                if (typeof start === 'number' && typeof end === 'number' && end > start) {
                    return active.value.substring(start, end);
                }
            }
            var sel = window.getSelection();
            var text = sel ? sel.toString() : '';
            if (text && text.length > 0) {
                return text;
            }
            var last = window.__cdLastEditable;
            if (last && (last.tagName === 'INPUT' || last.tagName === 'TEXTAREA')) {
                var s = window.__cdLastSelStart;
                var e = window.__cdLastSelEnd;
                if (typeof s === 'number' && typeof e === 'number' && e > s) {
                    return (last.value || '').substring(s, e);
                }
            }
            return '';
        } catch (err) {
            return '';
        }
    })();
    """

    /// One-tap Copy All (Ctrl+A + Ctrl+C): copies full text of focused input/editor, or entire page innerText.
    static let copyAllScript = """
    (function() {
        var el = window.__cdGetTargetEditable ? window.__cdGetTargetEditable() : null;
        var active = document.activeElement;
        var useEditable = el && (active === el || (Date.now() - (window.__cdLastEditableTime || 0) < 10000));

        if (useEditable) {
            try {
                el.focus();
                var tag = el.tagName ? el.tagName.toUpperCase() : '';
                if (tag === 'INPUT' || tag === 'TEXTAREA') {
                    var val = el.value || '';
                    el.select();
                    if (typeof el.setSelectionRange === 'function') {
                        el.setSelectionRange(0, val.length);
                    }
                    return JSON.stringify({ scope: 'input', text: val });
                } else if (el.isContentEditable) {
                    var range = document.createRange();
                    range.selectNodeContents(el);
                    var sel = window.getSelection();
                    sel.removeAllRanges();
                    sel.addRange(range);
                    return JSON.stringify({ scope: 'editor', text: el.innerText || sel.toString() || '' });
                }
            } catch (e) {}
        }

        try {
            var bodyRange = document.createRange();
            bodyRange.selectNodeContents(document.body);
            var pageSel = window.getSelection();
            pageSel.removeAllRanges();
            pageSel.addRange(bodyRange);
            var fullText = document.body.innerText || pageSel.toString() || '';
            return JSON.stringify({ scope: 'page', text: fullText });
        } catch (e) {
            return JSON.stringify({ scope: 'error', text: '' });
        }
    })();
    """

    /// Ctrl+V: Pastes native clipboard text into active/last-focused input, textarea, or contenteditable.
    static func pasteScript(text: String) -> String {
        let encoded: String
        if let data = try? JSONSerialization.data(withJSONObject: [text]),
           let json = String(data: data, encoding: .utf8) {
            encoded = json
        } else {
            let escaped = text
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
                .replacingOccurrences(of: "\n", with: "\\n")
                .replacingOccurrences(of: "\r", with: "\\r")
            encoded = "[\"\(escaped)\"]"
        }

        return """
        (function() {
            var pasteText = (\(encoded))[0];
            var el = window.__cdGetTargetEditable ? window.__cdGetTargetEditable() : document.activeElement;
            if (!el || el === document.body || el === document.documentElement) {
                return JSON.stringify({ ok: false, reason: 'no_target' });
            }

            try {
                el.focus();
                var tag = el.tagName ? el.tagName.toUpperCase() : '';

                if (tag === 'INPUT' || tag === 'TEXTAREA') {
                    var start = typeof el.selectionStart === 'number' ? el.selectionStart : (window.__cdLastSelStart ?? (el.value || '').length);
                    var end = typeof el.selectionEnd === 'number' ? el.selectionEnd : (window.__cdLastSelEnd ?? start);
                    if (typeof el.setSelectionRange === 'function') {
                        el.setSelectionRange(start, end);
                    }

                    // Try execCommand first for native undo/React/Vue compatibility
                    var beforeVal = el.value || '';
                    var inserted = false;
                    try {
                        inserted = document.execCommand('insertText', false, pasteText);
                    } catch (e) { inserted = false; }

                    if (!inserted || el.value === beforeVal) {
                        var newVal = beforeVal.slice(0, start) + pasteText + beforeVal.slice(end);
                        var proto = tag === 'TEXTAREA' ? window.HTMLTextAreaElement.prototype : window.HTMLInputElement.prototype;
                        var setter = Object.getOwnPropertyDescriptor(proto, 'value');
                        if (setter && setter.set) {
                            setter.set.call(el, newVal);
                        } else {
                            el.value = newVal;
                        }
                        var caret = start + pasteText.length;
                        if (typeof el.setSelectionRange === 'function') {
                            el.setSelectionRange(caret, caret);
                        }
                        el.dispatchEvent(new Event('input', { bubbles: true, cancelable: true }));
                        el.dispatchEvent(new Event('change', { bubbles: true }));
                    }
                    window.__cdLastSelStart = el.selectionStart;
                    window.__cdLastSelEnd = el.selectionEnd;
                    return JSON.stringify({ ok: true, target: 'input' });
                }

                if (el.isContentEditable) {
                    var sel = window.getSelection();
                    if ((!sel || sel.rangeCount === 0) && window.__cdLastRange) {
                        sel.removeAllRanges();
                        sel.addRange(window.__cdLastRange);
                    }
                    var ok = false;
                    try {
                        ok = document.execCommand('insertText', false, pasteText);
                    } catch (e) { ok = false; }

                    if (!ok) {
                        var range = (sel && sel.rangeCount > 0) ? sel.getRangeAt(0) : document.createRange();
                        range.deleteContents();
                        var textNode = document.createTextNode(pasteText);
                        range.insertNode(textNode);
                        range.setStartAfter(textNode);
                        range.collapse(true);
                        sel.removeAllRanges();
                        sel.addRange(range);
                        el.dispatchEvent(new Event('input', { bubbles: true }));
                    }
                    return JSON.stringify({ ok: true, target: 'editor' });
                }

                return JSON.stringify({ ok: false, reason: 'not_editable' });
            } catch (err) {
                return JSON.stringify({ ok: false, reason: String(err) });
            }
        })();
        """
    }

    /// Ctrl+X: Cuts selected text from active/last editable element and returns the cut string.
    static let cutSelectionScript = """
    (function() {
        var el = window.__cdGetTargetEditable ? window.__cdGetTargetEditable() : document.activeElement;
        if (!el) return JSON.stringify({ ok: false, text: '' });

        try {
            el.focus();
            var tag = el.tagName ? el.tagName.toUpperCase() : '';
            if (tag === 'INPUT' || tag === 'TEXTAREA') {
                var start = typeof el.selectionStart === 'number' ? el.selectionStart : (window.__cdLastSelStart ?? 0);
                var end = typeof el.selectionEnd === 'number' ? el.selectionEnd : (window.__cdLastSelEnd ?? 0);
                if (end <= start) return JSON.stringify({ ok: false, text: '' });
                var cutText = (el.value || '').substring(start, end);
                var newVal = (el.value || '').slice(0, start) + (el.value || '').slice(end);
                var proto = tag === 'TEXTAREA' ? window.HTMLTextAreaElement.prototype : window.HTMLInputElement.prototype;
                var setter = Object.getOwnPropertyDescriptor(proto, 'value');
                if (setter && setter.set) {
                    setter.set.call(el, newVal);
                } else {
                    el.value = newVal;
                }
                if (typeof el.setSelectionRange === 'function') {
                    el.setSelectionRange(start, start);
                }
                el.dispatchEvent(new Event('input', { bubbles: true }));
                el.dispatchEvent(new Event('change', { bubbles: true }));
                return JSON.stringify({ ok: true, text: cutText });
            }

            if (el.isContentEditable) {
                var sel = window.getSelection();
                var text = sel ? sel.toString() : '';
                if (!text) return JSON.stringify({ ok: false, text: '' });
                document.execCommand('delete', false, null);
                return JSON.stringify({ ok: true, text: text });
            }

            return JSON.stringify({ ok: false, text: '' });
        } catch (err) {
            return JSON.stringify({ ok: false, text: '' });
        }
    })();
    """

    /// Ctrl+Z: Undo inside active/last editable element.
    static let undoScript = """
    (function() {
        var el = window.__cdGetTargetEditable ? window.__cdGetTargetEditable() : document.activeElement;
        if (el && el.focus) {
            try { el.focus(); } catch (e) {}
        }
        try {
            var ok = document.execCommand('undo', false, null);
            return ok ? 'ok' : 'noop';
        } catch (e) {
            return 'error';
        }
    })();
    """

    /// Apply zoom scale on iOS WKWebView via CSS zoom.
    static func zoomScript(scale: Double) -> String {
        let clamped = max(0.5, min(2.0, scale))
        return "document.documentElement.style.zoom = '\(clamped)';"
    }

    /// Find text in page (Ctrl+F).
    static func findInPageScript(query: String, backward: Bool) -> String {
        let encoded: String
        if let data = try? JSONSerialization.data(withJSONObject: [query]),
           let json = String(data: data, encoding: .utf8) {
            encoded = json
        } else {
            encoded = "[\"\"]"
        }
        let dir = backward ? "true" : "false"
        return """
        (function() {
            var q = (\(encoded))[0];
            if (!q) return false;
            return window.find(q, false, \(dir), true, false, false, false);
        })();
        """
    }
}
