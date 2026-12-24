import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/core/error_text.dart';

DioException _dio(DioExceptionType type, {Object? data, int? status}) {
  final req = RequestOptions(path: '/x');
  return DioException(
    requestOptions: req,
    type: type,
    response: data == null && status == null ? null : Response(requestOptions: req, data: data, statusCode: status),
  );
}

void main() {
  test('the server\'s own plain detail is what the member reads', () {
    final e = _dio(DioExceptionType.badResponse, data: {'detail': 'This connection cannot be repaired. Connect the bank again instead.'}, status: 400);
    expect(errorText(e), 'This connection cannot be repaired. Connect the bank again instead.');
  });

  test('never the stack of Dio internals', () {
    final e = _dio(DioExceptionType.badResponse, data: 'not json', status: 404);
    expect(errorText(e), 'Something went wrong. Please try again.');
    expect(errorText(e), isNot(contains('validateStatus')));
    expect(errorText(e, fallback: 'Could not start.'), 'Could not start.');
  });

  test('a validation error list reads as its first message', () {
    final e = _dio(DioExceptionType.badResponse, data: {'detail': [{'msg': 'Field required'}]}, status: 422);
    expect(errorText(e), 'Field required');
  });

  test('an HTML refusal from a proxy or firewall says it was blocked before reaching MoneyMan and names apostrophes', () {
    final e = _dio(DioExceptionType.badResponse, data: '<html><body><h1>403 Forbidden</h1> Request blocked by security rules</body></html>', status: 403);
    final text = errorText(e);
    expect(text, contains('blocked before it reached MoneyMan (error 403)'));
    expect(text, contains('apostrophes'));
    expect(text, isNot(contains('check your connection')));
    // MoneyMan's own 403 (JSON with a detail) is shown as written, not mistaken for a proxy
    expect(errorText(_dio(DioExceptionType.badResponse, data: {'detail': 'Admins only.'}, status: 403)), 'Admins only.');
  });

  test('a server error says the server had a problem, not that the connection is bad', () {
    final e = _dio(DioExceptionType.badResponse, data: 'Internal Server Error', status: 500);
    expect(errorText(e), contains('server ran into a problem (error 500)'));
    expect(errorText(e), isNot(contains('connection')));
    expect(errorText(_dio(DioExceptionType.badResponse, data: {'detail': 'Boom'}, status: 500)), 'Boom');   // its own words still win
  });

  test('no connection and slow answers have their own wording', () {
    expect(errorText(_dio(DioExceptionType.connectionError)), contains('Could not reach MoneyMan'));
    expect(errorText(_dio(DioExceptionType.connectionTimeout)), contains('Could not reach MoneyMan'));
    expect(errorText(_dio(DioExceptionType.receiveTimeout)), contains('took too long'));
  });

  test('a plain exception loses its "Exception:" prefix; an empty one falls back', () {
    expect(errorText(Exception('no network')), 'no network');
    expect(errorText(Exception('')), 'Something went wrong. Please try again.');
  });
}
