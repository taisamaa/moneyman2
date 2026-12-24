import 'dart:convert';

import 'file_download_io.dart' if (dart.library.html) 'file_download_web.dart' as impl;

/// Saves [content] (UTF-8 text) as a file named [filename] to the device —
/// a browser download on web, the OS's native save-file picker (via
/// file_picker's `saveFile`, which only implements this on native — it
/// throws on web) elsewhere. No new dependency: reuses file_picker, already
/// used for statement/position imports.
Future<void> saveTextFile(String filename, String content) =>
    impl.saveTextFile(filename, utf8.encode(content));
