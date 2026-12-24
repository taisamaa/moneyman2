// Native (Android/iOS/desktop) implementation of file_download.dart —
// selected via the conditional export when dart:library.html is NOT
// available. file_picker's saveFile only implements the actual write on
// these platforms (it throws UnimplementedError on web, hence the split).
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';

Future<void> saveTextFile(String filename, List<int> bytes) async {
  await FilePicker.platform.saveFile(
    fileName: filename,
    bytes: Uint8List.fromList(bytes),
    type: FileType.custom,
    allowedExtensions: ['csv'],
  );
}
