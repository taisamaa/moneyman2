// Web implementation of file_download.dart — selected via the conditional
// export when dart:library.html is available (i.e. running in a browser).
import 'dart:html' as html;
import 'dart:typed_data';

Future<void> saveTextFile(String filename, List<int> bytes) async {
  final blob = html.Blob([Uint8List.fromList(bytes)], 'text/csv');
  final url = html.Url.createObjectUrlFromBlob(blob);
  html.AnchorElement(href: url)
    ..setAttribute('download', filename)
    ..click();
  html.Url.revokeObjectUrl(url);
}
