// Web implementation of plaid_script.dart: adds Plaid's Link script to the page, once, and waits for it.
import 'dart:async';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

// Plaid's terms require loading this from Plaid, so it cannot be bundled with the app.
const _src = 'https://cdn.plaid.com/link/v2/stable/link-initialize.js';

Future<void>? _loading;

Future<void> ensurePlaidScript() {
  final inFlight = _loading;
  if (inFlight != null) return inFlight;
  final done = Completer<void>();
  final script = web.HTMLScriptElement()
    ..src = _src
    ..async = true;
  script.onload = ((web.Event _) => done.complete()).toJS;
  script.onerror = ((web.Event _) {
    script.remove();
    _loading = null; // let the next attempt try again
    done.completeError(Exception('Could not load Plaid Link from cdn.plaid.com. Check this browser\'s connection and content blockers, then try again'));
  }).toJS;
  web.document.head!.append(script);
  return _loading = done.future;
}
