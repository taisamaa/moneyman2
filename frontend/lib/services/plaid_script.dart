import 'plaid_script_stub.dart' if (dart.library.js_interop) 'plaid_script_web.dart' as impl;

/// Makes sure Plaid's Link script is loaded before a bank is linked. Only the web app needs it (the phone apps bring Plaid's native SDK),
/// and it is fetched from Plaid when a member actually starts linking a bank, not on every page load, so a browser that never links a
/// bank never contacts Plaid.
Future<void> ensurePlaidScript() => impl.ensurePlaidScript();
