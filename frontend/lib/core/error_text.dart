import 'package:dio/dio.dart';

/// A sentence a person can read for an error from the API: the server's own plain `detail` when it sent one, a clear line for "cannot
/// reach the server" and "took too long", and otherwise [fallback]. Never a stack of Dio's internals ("RequestOptions.validateStatus was
/// configured to throw..."), which is what printing the exception gives.
String errorText(Object error, {String fallback = 'Something went wrong. Please try again.'}) {
  if (error is DioException) {
    final data = error.response?.data;
    if (data is Map && data['detail'] is String && (data['detail'] as String).trim().isNotEmpty) {
      return (data['detail'] as String).trim();
    }
    if (data is Map && data['detail'] is List && (data['detail'] as List).isNotEmpty) {
      final first = (data['detail'] as List).first;
      if (first is Map && first['msg'] is String) return first['msg'] as String; // a request the server could not read
    }
    final status = error.response?.statusCode;
    // A refusal that is not MoneyMan's own JSON (an HTML page, plain text) came from something in front of the server: a reverse proxy or
    // firewall. A rule that treats an apostrophe in a name as an attack is the classic case, so say where to look.
    if ((status == 403 || status == 406 || status == 400) && data is String && data.trim().isNotEmpty && !(data.trimLeft().startsWith('{'))) {
      return 'The request was blocked before it reached MoneyMan (error $status). A proxy or firewall in front of the server may be rejecting it; '
          'it sometimes does that to characters such as apostrophes.';
    }
    if (status != null && status >= 500) {
      return 'The server ran into a problem (error $status). If it keeps happening, check the server log.';
    }
    switch (error.type) {
      case DioExceptionType.connectionError:
      case DioExceptionType.connectionTimeout:
        return 'Could not reach MoneyMan. Check your connection and try again.';
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
        return 'MoneyMan took too long to answer. Try again in a moment.';
      default:
        return fallback;
    }
  }
  final text = error.toString().replaceFirst('Exception: ', '').trim();
  return text.isEmpty ? fallback : text;
}
