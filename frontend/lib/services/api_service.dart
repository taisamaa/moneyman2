import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import 'auth_token_storage.dart';
import 'backend_config.dart';

class ApiService {
  // Singleton so every screen shares one Dio instance and a single base URL
  // that can be reconfigured at runtime when the user switches backends.
  static final ApiService _instance = ApiService._internal();
  factory ApiService() => _instance;
  ApiService._internal() {
    _dio.interceptors.add(_authInterceptor());
  }

  final Dio _dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 5),
    receiveTimeout: const Duration(seconds: 5),
  ));

  /// Flips to false whenever the session is force-cleared (refresh failed, or
  /// explicit logout). The app root listens to this to route back to login.
  /// Starts true so app startup logic (which checks storage directly) isn't
  /// short-circuited before it's had a chance to run.
  static final ValueNotifier<bool> isLoggedIn = ValueNotifier<bool>(true);

  /// The ledger every data request runs in, sent as `X-Ledger-Id`. Set by
  /// LedgerController after login / when the user switches ledgers; the
  /// backend checks the user is a member and refuses anything else.
  static int? activeLedgerId;

  /// Called when the backend answers 403 with a ledger error code
  /// (`no_ledger`: the user belongs to none, `not_a_member`: the chosen
  /// ledger isn't theirs any more). LedgerController listens.
  static void Function(String code)? onLedgerError;

  /// Called when the backend answers 403 `password_change_required`: this account is still on a temporary password and the server
  /// refuses everything but changing it. main.dart shows the forced change screen.
  static void Function()? onPasswordChangeRequired;

  // In-flight refresh so concurrent 401s only trigger one refresh call.
  Future<bool>? _refreshing;

  InterceptorsWrapper _authInterceptor() {
    return InterceptorsWrapper(
      onRequest: (options, handler) async {
        // Don't attach a stale/absent token to the auth endpoints themselves.
        if (!options.path.contains('/auth/login') &&
            !options.path.contains('/auth/refresh')) {
          final token = await AuthTokenStorage.getAccessToken();
          if (token != null) {
            options.headers['Authorization'] = 'Bearer $token';
          }
        }
        final ledgerId = activeLedgerId;
        if (ledgerId != null && !options.path.startsWith('/auth/')) {
          options.headers['X-Ledger-Id'] = '$ledgerId';
        }
        handler.next(options);
      },
      onError: (error, handler) async {
        final path = error.requestOptions.path;
        final isAuthEndpoint = path.contains('/auth/login') ||
            path.contains('/auth/refresh') ||
            path.contains('/auth/logout');
        // A 401 on a non-auth endpoint isn't always a stale access token —
        // e.g. POST /auth/password also 401s for a simple wrong *current*
        // password, which a real access-token refresh can never fix. Without
        // this guard, retrying via _dio.fetch() below re-enters this same
        // interceptor for the retried request too, and a 401 that isn't
        // actually about token expiry repeats forever: refresh succeeds
        // (the session is fine), the retry 401s again for the same
        // non-token reason, forever, spinning the caller's UI indefinitely.
        // One retry per original request is enough — if that still 401s,
        // let the real error (e.g. "Current password is incorrect") reach
        // the caller instead of masking it as an endless retry loop.
        final detail = error.response?.data is Map ? (error.response!.data as Map)['detail'] : null;
        if (error.response?.statusCode == 403 && detail is Map && detail['code'] == 'password_change_required') {
          onPasswordChangeRequired?.call();
        } else if (error.response?.statusCode == 403 && detail is Map && detail['code'] is String) {
          onLedgerError?.call(detail['code'] as String);
        }
        final alreadyRetried = error.requestOptions.extra['retriedAfterRefresh'] == true;
        if (error.response?.statusCode == 401 && !isAuthEndpoint && !alreadyRetried) {
          final refreshed = await _attemptRefresh();
          if (refreshed) {
            try {
              final token = await AuthTokenStorage.getAccessToken();
              final opts = error.requestOptions;
              opts.headers['Authorization'] = 'Bearer $token';
              opts.extra['retriedAfterRefresh'] = true;
              final response = await _dio.fetch(opts);
              return handler.resolve(response);
            } catch (e) {
              return handler.next(error);
            }
          } else {
            await AuthTokenStorage.clear();
            isLoggedIn.value = false;
          }
        }
        handler.next(error);
      },
    );
  }

  /// Ensures only one refresh call runs at a time, sharing the result across
  /// any requests that hit a 401 concurrently.
  Future<bool> _attemptRefresh() {
    return _refreshing ??= _doRefresh().whenComplete(() => _refreshing = null);
  }

  Future<bool> _doRefresh() async {
    final refreshToken = await AuthTokenStorage.getRefreshToken();
    if (refreshToken == null) return false;
    try {
      final response = await _dio.post('/auth/refresh', data: {'refresh_token': refreshToken});
      final access = response.data['access_token'] as String;
      final refresh = response.data['refresh_token'] as String;
      await AuthTokenStorage.saveTokens(access, refresh);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Point the active client at [baseUrl] (host root, no `/api`). Call once on
  /// startup with the stored URL, and again whenever the user switches.
  void configure(String baseUrl) {
    _dio.options.baseUrl = '${BackendConfig.normalizeUrl(baseUrl)}/api';
  }

  /// The active base URL including the `/api` suffix, or empty before configure.
  String get baseUrl => _dio.options.baseUrl;

  /// Probe a candidate backend's `/api/version` without disturbing the active
  /// client. Used to verify compatibility before committing to a switch.
  Future<BackendProbe> probeVersion(String baseUrl) async {
    final root = BackendConfig.normalizeUrl(baseUrl);
    final probe = Dio(BaseOptions(
      connectTimeout: const Duration(seconds: 5),
      receiveTimeout: const Duration(seconds: 5),
    ));
    try {
      final resp = await probe.get('$root/api/version');
      final data = Map<String, dynamic>.from(resp.data as Map);
      return BackendProbe(
        reachable: true,
        hasVersionEndpoint: true,
        name: data['name'] as String?,
        apiVersion: data['api_version'] as String?,
        env: data['env'] as String?,
      );
    } on DioException catch (e) {
      // A 404 means the host is up but predates the version endpoint (pre-v2).
      if (e.response?.statusCode == 404) {
        return const BackendProbe(reachable: true, hasVersionEndpoint: false);
      }
      return BackendProbe(
        reachable: false,
        hasVersionEndpoint: false,
        error: e.message ?? e.toString(),
      );
    } catch (e) {
      return BackendProbe(
        reachable: false,
        hasVersionEndpoint: false,
        error: e.toString(),
      );
    } finally {
      // This is a throwaway probe client (separate from the shared _dio
      // instance) — close it so its underlying HTTP connection isn't leaked.
      probe.close();
    }
  }

  /// Shared error-logging/rethrow wrapper for every endpoint call below, so
  /// each method only needs to describe its request instead of repeating a
  /// try/catch/print/rethrow block.
  /// Operations that legitimately take a while — a bank sync or a full history
  /// re-scan downloads and categorizes hundreds of transactions through Plaid —
  /// get a long timeout. The client-wide 5 s limit (right for everything else,
  /// so a dead server is noticed quickly) made these fail with a DioException
  /// "timeout" even though the server carried on and finished.
  static const Duration _longTimeout = Duration(minutes: 5);

  /// For uploads that parse a file server-side (receive/send limits only).
  static final Options _longRunning = Options(
    sendTimeout: _longTimeout,
    receiveTimeout: _longTimeout,
  );

  /// Body-less POST with long timeouts INCLUDING the connect timeout. That
  /// matters on the web build: the browser adapter treats connectTimeout as
  /// "time until the server starts answering", and a long-running request
  /// doesn't start answering until it's finished — so raising only the receive
  /// timeout (all `Options` can do) would still fail after 5 s in a browser.
  /// `fetch` with a full RequestOptions is the way to set it per request.
  Future<Response<dynamic>> _postLong(String path) => _dio.fetch<dynamic>(RequestOptions(
        path: path,
        method: 'POST',
        baseUrl: _dio.options.baseUrl,
        connectTimeout: _longTimeout,
        sendTimeout: _longTimeout,
        receiveTimeout: _longTimeout,
      ));

  Future<T> _guard<T>(Future<T> Function() body) async {
    try {
      return await body();
    } catch (e) {
      print('Network Error: $e');
      rethrow;
    }
  }

  Future<List<dynamic>> getAccounts() => _guard(() async {
        final response = await _dio.get('/accounts');
        return response.data;
      });

  Future<List<dynamic>> getBuckets() => _guard(() async {
        final response = await _dio.get('/buckets');
        return response.data;
      });

  Future<Map<String, dynamic>> createAccount(Map<String, dynamic> data) =>
      _guard(() async {
        final response = await _dio.post('/accounts', data: data);
        return response.data;
      });

  Future<void> deleteAccount(int id) => _guard(() async {
        await _dio.delete('/accounts/$id');
      });

  Future<Map<String, dynamic>> createBucket(Map<String, dynamic> data) =>
      _guard(() async {
        final response = await _dio.post('/buckets', data: data);
        return response.data;
      });

  Future<void> deleteBucket(int id) => _guard(() async {
        await _dio.delete('/buckets/$id');
      });

  /// Update an account's balance, and optionally rename it. When [name] is
  /// provided the backend enforces that it is unique across accounts.
  Future<Map<String, dynamic>> updateAccountBalance(int accountId, double newBalance,
      {String? name}) =>
      _guard(() async {
        final data = <String, dynamic>{'balance': newBalance};
        if (name != null) data['name'] = name;
        final response = await _dio.put('/accounts/$accountId', data: data);
        return response.data;
      });

  /// Update a bucket. Pass [includeMaxLimit] true to apply [maxLimit] (which may
  /// be null to clear the cap); leave it false to leave the existing cap as-is.
  /// [goal] carries the v0.11.0 goal fields (target_amount, target_date, icon, color, status): only
  /// the keys present are sent, and a null value clears that field on the server.
  Future<Map<String, dynamic>> updateBucket(
    int bucketId,
    List<Map<String, dynamic>> allocations, {
    double? balance,
    double? maxLimit,
    bool includeMaxLimit = false,
    String? name,
    Map<String, dynamic>? goal,
    List<Map<String, dynamic>>? linkedAccounts, // retirement goals: the accounts it totals
  }) =>
      _guard(() async {
        final data = <String, dynamic>{'allocations': allocations};
        if (linkedAccounts != null) data['linked_accounts'] = linkedAccounts;
        if (balance != null) data['balance'] = balance;
        if (includeMaxLimit) data['max_limit'] = maxLimit; // null clears the cap
        if (name != null) data['name'] = name; // backend enforces uniqueness
        if (goal != null) data.addAll(goal);
        final response = await _dio.put('/buckets/$bucketId', data: data);
        return response.data;
      });

  /// Every change to a goal's balance, newest first.
  Future<List<dynamic>> getBucketHistory(int bucketId, {int? limit}) => _guard(() async {
        final response = await _dio.get('/buckets/$bucketId/history',
            queryParameters: limit == null ? null : {'limit': limit});
        return response.data;
      });

  // ── Income sources and Routing (v0.11.0) ──────────────────────────────────

  Future<List<dynamic>> getIncomeSources() => _guard(() async {
        final response = await _dio.get('/income-sources');
        return response.data;
      });

  Future<Map<String, dynamic>> createIncomeSource(Map<String, dynamic> data) => _guard(() async {
        final response = await _dio.post('/income-sources', data: data);
        return Map<String, dynamic>.from(response.data as Map);
      });

  Future<Map<String, dynamic>> updateIncomeSource(int id, Map<String, dynamic> data) => _guard(() async {
        final response = await _dio.put('/income-sources/$id', data: data);
        return Map<String, dynamic>.from(response.data as Map);
      });

  Future<void> deleteIncomeSource(int id) => _guard(() async {
        await _dio.delete('/income-sources/$id');
      });

  /// How each income is split between goals, the issues worth fixing, and a summary.
  Future<Map<String, dynamic>> getRouting() => _guard(() async {
        final response = await _dio.get('/routing');
        return Map<String, dynamic>.from(response.data as Map);
      });

  /// Applies one fix for a short goal. The response's `undo` is the goal's previous rules, ready to send back to [updateBucket].
  Future<Map<String, dynamic>> applyRoutingFix(int bucketId, {int optionIndex = 0}) => _guard(() async {
        final response = await _dio.post('/routing/fix', data: {'bucket_id': bucketId, 'option_index': optionIndex});
        return Map<String, dynamic>.from(response.data as Map);
      });

  // ── Dashboard Overview (v0.11.0) ──────────────────────────────────────────

  Future<Map<String, dynamic>> getDashboardOverview() => _guard(() async {
        final response = await _dio.get('/dashboard/overview');
        return Map<String, dynamic>.from(response.data as Map);
      });

  /// The caller's own Overview layout (the MoneyMan default until they customize it).
  Future<Map<String, dynamic>> getDashboardLayout() => _guard(() async {
        final response = await _dio.get('/dashboard/layout');
        return Map<String, dynamic>.from(response.data as Map);
      });

  Future<Map<String, dynamic>> saveDashboardLayout(List<Map<String, dynamic>> widgets) => _guard(() async {
        final response = await _dio.put('/dashboard/layout', data: {'widgets': widgets});
        return Map<String, dynamic>.from(response.data as Map);
      });

  Future<Map<String, dynamic>> resetDashboardLayout() => _guard(() async {
        final response = await _dio.delete('/dashboard/layout');
        return Map<String, dynamic>.from(response.data as Map);
      });

  // ── Home planner (v0.11.0) ────────────────────────────────────────────────

  /// Weekly national average mortgage rates; `rates` is null when they could not be loaded.
  Future<Map<String, dynamic>> getHomeRates() => _guard(() async {
        final response = await _dio.get('/home/rates');
        return Map<String, dynamic>.from(response.data as Map);
      });

  Future<Map<String, dynamic>> getHomePrefill() => _guard(() async {
        final response = await _dio.get('/home/prefill');
        return Map<String, dynamic>.from(response.data as Map);
      });

  Future<List<dynamic>> getHomeScenarios() => _guard(() async {
        final response = await _dio.get('/home/scenarios');
        return response.data;
      });

  Future<Map<String, dynamic>> createHomeScenario(String name, Map<String, dynamic> data) => _guard(() async {
        final response = await _dio.post('/home/scenarios', data: {'name': name, 'data': data});
        return Map<String, dynamic>.from(response.data as Map);
      });

  Future<void> deleteHomeScenario(int id) => _guard(() async {
        await _dio.delete('/home/scenarios/$id');
      });

  /// The release version the connected server reports (e.g. "0.11.0"), or null for a server that predates it.
  /// The server's time zone and the date it is using right now ({timezone, server_date}); empty from a server older than v0.13.3.
  Future<Map<String, dynamic>> getServerClock() => _guard(() async {
        final response = await _dio.get('/version');
        final d = Map<String, dynamic>.from(response.data as Map);
        return {if (d['timezone'] != null) 'timezone': d['timezone'], if (d['server_date'] != null) 'server_date': d['server_date']};
      });

  Future<String?> getServerAppVersion() => _guard(() async {
        final response = await _dio.get('/version');
        return (response.data as Map)['app_version'] as String?;
      });

  // ── In-app update (v0.13.1): the app this server carries ──
  /// {available, version, notes, sha256, size}; `available` is false when the server has no app staged.
  Future<Map<String, dynamic>> getAppUpdate() => _guard(() async {
        final response = await _dio.get('/app-update');
        return Map<String, dynamic>.from(response.data);
      });

  /// Downloads the staged APK to [savePath], reporting 0..1 progress.
  Future<void> downloadAppUpdate(String savePath, void Function(double) onProgress) => _guard(() async {
        await _dio.download(
          '/app-update/apk',
          savePath,
          options: Options(receiveTimeout: const Duration(minutes: 10)),
          onReceiveProgress: (got, total) {
            if (total > 0) onProgress(got / total);
          },
        );
      });

  Future<void> recordBucketPayment(int bucketId, double amount, String? sourceAccountName) =>
      _guard(() async {
        final Map<String, dynamic> body = {'amount': amount};
        if (sourceAccountName != null && sourceAccountName.isNotEmpty) {
          body['source_account_name'] = sourceAccountName;
        }
        await _dio.post('/buckets/$bucketId/payments', data: body);
      });

  /// Upload an OFX/QFX or CSV statement. Pass [apply] false to preview what
  /// would change without writing anything; true to commit the balance update.
  Future<Map<String, dynamic>> importStatement({
    required int accountId,
    required String filename,
    required List<int> bytes,
    bool apply = false,
  }) =>
      _guard(() async {
        final form = FormData.fromMap({
          'account_id': accountId,
          'apply': apply,
          'file': MultipartFile.fromBytes(bytes, filename: filename),
        });
        final response = await _dio.post('/import/statement', data: form, options: _longRunning);
        return response.data;
      });

  /// Balance-over-time points for one account (for the analysis chart).
  Future<Map<String, dynamic>> getAccountHistory(int accountId) => _guard(() async {
        final response = await _dio.get('/accounts/$accountId/history');
        return response.data;
      });

  /// Per-account analysis: month-to-month / YTD / total / specific-year %
  /// change plus balances. Pass [year] to pick the month-to-month year.
  Future<Map<String, dynamic>> getAccountAnalysis(int accountId, {int? year}) =>
      _guard(() async {
        final qp = <String, dynamic>{};
        if (year != null) qp['year'] = year;
        final response =
            await _dio.get('/accounts/$accountId/analysis', queryParameters: qp);
        return response.data;
      });

  /// Records a deposit and routes it into goals. [incomeSourceId] names which income it is (see Routing); without it only the
  /// rules that apply to every deposit are used.
  Future<void> recordAccountDeposit(int accountId, double amount, {int? incomeSourceId}) => _guard(() async {
        await _dio.post('/accounts/$accountId/deposit',
            data: {'amount': amount, 'income_source_id': ?incomeSourceId});
      });

  /// Backfill a past balance for this account (e.g. a HYSA/401k total from
  /// an earlier month) — adds a dated point to the trend chart only; the
  /// account's current live balance is untouched.
  Future<Map<String, dynamic>> addBalanceHistoryEntry(
    int accountId,
    double balance,
    DateTime recordedAt,
  ) =>
      _guard(() async {
        final response = await _dio.post('/accounts/$accountId/history', data: {
          'balance': balance,
          'recorded_at': recordedAt.toIso8601String(),
        });
        return response.data;
      });

  Future<Map<String, dynamic>> updateBalanceHistoryEntry(
    int accountId,
    int entryId, {
    double? balance,
    DateTime? recordedAt,
  }) =>
      _guard(() async {
        final data = <String, dynamic>{};
        if (balance != null) data['balance'] = balance;
        if (recordedAt != null) data['recorded_at'] = recordedAt.toIso8601String();
        final response = await _dio.put('/accounts/$accountId/history/$entryId', data: data);
        return response.data;
      });

  Future<void> deleteBalanceHistoryEntry(int accountId, int entryId) => _guard(() async {
        await _dio.delete('/accounts/$accountId/history/$entryId');
      });

  /// Net-worth-over-time points across all eligible accounts (for the
  /// dashboard trend chart).
  Future<Map<String, dynamic>> getNetWorthHistory() => _guard(() async {
        final response = await _dio.get('/accounts/net-worth-history');
        return response.data;
      });

  /// Current net worth split into cash / investments / debt — same accounts
  /// and total as [getNetWorthHistory]'s latest point.
  Future<Map<String, dynamic>> getNetWorthBreakdown() => _guard(() async {
        final response = await _dio.get('/accounts/net-worth-breakdown');
        return response.data;
      });

  // -------------------------------------------------------------------------
  // Investments
  // -------------------------------------------------------------------------

  /// List investment accounts with rolled-up cost basis / value / gain / ST-LT
  /// and period gain. [range] is one of ytd | 1y | all | custom (with [start]).
  Future<List<dynamic>> getInvestments({String range = 'ytd', String? start}) =>
      _guard(() async {
        final qp = <String, dynamic>{'range': range};
        if (start != null) qp['start'] = start;
        final response = await _dio.get('/investments', queryParameters: qp);
        return response.data;
      });

  Future<Map<String, dynamic>> getInvestmentDetail(int accountId,
      {String range = 'ytd', String? start}) =>
      _guard(() async {
        final qp = <String, dynamic>{'range': range};
        if (start != null) qp['start'] = start;
        final response =
            await _dio.get('/investments/$accountId', queryParameters: qp);
        return response.data;
      });

  /// Value-over-time series for the whole investment portfolio (account null)
  /// or one account, for the chart.
  Future<List<dynamic>> getInvestmentHistory({int? accountId, String? start}) =>
      _guard(() async {
        final qp = <String, dynamic>{};
        if (start != null) qp['start'] = start;
        final path =
            accountId == null ? '/investments/history' : '/investments/$accountId/history';
        final response = await _dio.get(path, queryParameters: qp);
        return response.data;
      });

  /// Daily closes of the S&P 500, Dow and Nasdaq Composite (FRED) for comparing the portfolio. `series` is null when none can be loaded.
  Future<Map<String, dynamic>> getMarketIndices({String? start, String? end}) => _guard(() async {
        final response = await _dio.get('/market/indices', queryParameters: {'start': ?start, 'end': ?end});
        return response.data;
      });

  /// The portfolio's return with the member's own deposits taken out, and which accounts that covers.
  Future<Map<String, dynamic>> getPortfolioPerformance({String? start, String? end}) => _guard(() async {
        final response =
            await _dio.get('/investments/performance', queryParameters: {'start': ?start, 'end': ?end});
        return response.data;
      });

  /// Invested / value / gain grouped by each lot's purchase year for one
  /// investment account (plus a per-ticker rollup within each year).
  Future<Map<String, dynamic>> getInvestmentByYear(int accountId) => _guard(() async {
        final response = await _dio.get('/investments/$accountId/by-year');
        return response.data;
      });

  /// Invested / value / gain grouped by purchase year, across the whole
  /// portfolio (every investment-tracked account combined).
  Future<Map<String, dynamic>> getPortfolioByYear() => _guard(() async {
        final response = await _dio.get('/investments/by-year');
        return response.data;
      });

  Future<Map<String, dynamic>> addLot(
    int accountId, {
    required String ticker,
    required double shares,
    required double pricePerShare,
    String? acquiredOn,
    String? name,
  }) =>
      _guard(() async {
        final data = <String, dynamic>{
          'ticker': ticker,
          'shares': shares,
          'price_per_share': pricePerShare,
        };
        if (acquiredOn != null) data['acquired_on'] = acquiredOn;
        if (name != null) data['name'] = name;
        final response = await _dio.post('/investments/$accountId/lots', data: data);
        return response.data;
      });

  Future<void> deleteLot(int lotId) => _guard(() async {
        await _dio.delete('/investments/lots/$lotId');
      });

  Future<Map<String, dynamic>> addContribution(
    int accountId, {
    required double amount,
    required String on,
    required List<Map<String, dynamic>> splits,
  }) =>
      _guard(() async {
        final response = await _dio.post('/investments/$accountId/contributions',
            data: {'amount': amount, 'on': on, 'splits': splits});
        return response.data;
      });

  /// Check whether a ticker resolves to a live price (catches typos like APPL).
  /// Returns {symbol, valid, price, configured}. `valid` is null when no key is
  /// configured (can't verify).
  Future<Map<String, dynamic>> validateTicker(String symbol) => _guard(() async {
        final response = await _dio.get('/investments/validate-ticker',
            queryParameters: {'symbol': symbol});
        return response.data;
      });

  /// Correct a holding's ticker symbol. Merges into an existing same-account
  /// holding if one already uses the corrected symbol.
  Future<Map<String, dynamic>> renameHoldingTicker(int holdingId, String ticker) =>
      _guard(() async {
        final response = await _dio.post('/investments/holdings/$holdingId/ticker',
            data: {'ticker': ticker});
        return response.data;
      });

  Future<void> setHoldingManualPrice(int holdingId, double price) => _guard(() async {
        await _dio.post('/investments/holdings/$holdingId/manual-price',
            data: {'price': price});
      });

  Future<void> setAccountTracking(int accountId, bool isInvestment) => _guard(() async {
        await _dio.post('/investments/$accountId/tracking',
            data: {'is_investment': isInvestment});
      });

  /// Flip an investment account between "still itemizing" (balance = your
  /// entered total) and "fully itemized" (balance = holdings' live value).
  Future<Map<String, dynamic>> setAccountLotDriven(int accountId, bool lotDriven) =>
      _guard(() async {
        final response = await _dio.post('/investments/$accountId/lot-driven',
            data: {'lot_driven': lotDriven});
        return response.data;
      });

  /// Import holdings from a Fidelity Positions CSV or NetBenefits 401k PDF.
  /// Pass [apply] false to preview the parsed positions, true to seed them.
  Future<Map<String, dynamic>> importPositions({
    required int accountId,
    required String filename,
    required List<int> bytes,
    bool apply = false,
  }) =>
      _guard(() async {
        final form = FormData.fromMap({
          'apply': apply,
          'file': MultipartFile.fromBytes(bytes, filename: filename),
        });
        final response =
            await _dio.post('/investments/$accountId/import', data: form, options: _longRunning);
        return response.data;
      });

  /// Refresh live quotes and recompute values. Returns a map that includes
  /// `price_api_configured` so the caller can prompt for a key when missing.
  Future<Map<String, dynamic>> refreshPrices() => _guard(() async {
        final response = await _postLong('/investments/refresh-prices');
        return response.data;
      });

  // -------------------------------------------------------------------------
  // Settings — market-price API credentials (prompted in-app on first use)
  // -------------------------------------------------------------------------

  Future<Map<String, dynamic>> getPriceSettings() => _guard(() async {
        final response = await _dio.get('/settings/prices');
        return response.data;
      });

  /// Live diagnostic: force-fetch AAPL + every held ticker and report which ones
  /// the provider could price. Returns {configured, valid, sample_price, quoted,
  /// total, results:[{ticker, price}]}.
  Future<Map<String, dynamic>> testPriceSettings() => _guard(() async {
        final response = await _dio.get('/settings/prices/test');
        return response.data;
      });

  /// Save the price API key/provider and validate it with one live quote.
  /// Returns `{configured, provider, valid, sample}`.
  Future<Map<String, dynamic>> savePriceSettings(
      {required String provider, required String apiKey}) =>
      _guard(() async {
        final response = await _dio.put('/settings/prices',
            data: {'provider': provider, 'api_key': apiKey});
        return response.data;
      });

  // -------------------------------------------------------------------------
  // Expenses / income
  // -------------------------------------------------------------------------

  /// Import a CSV/OFX/PDF statement (any bank, credit card or checking).
  /// Set [apply] false to preview without writing anything.
  /// [monthStart]/[monthEnd] (ISO dates, inclusive) scope the import to one
  /// calendar month — pass both when the statement's billing cycle doesn't
  /// line up with the calendar, so transactions outside that month are left
  /// out rather than silently imported.
  Future<Map<String, dynamic>> importExpenseStatement({
    required int accountId,
    required String filename,
    required List<int> bytes,
    bool apply = false,
    String? monthStart,
    String? monthEnd,
    bool acceptUnverified = false,
    int? section,
  }) =>
      _guard(() async {
        final form = FormData.fromMap({
          'account_id': accountId,
          'apply': apply,
          if (section != null) 'section': section,
          if (acceptUnverified) 'accept_unverified': true,
          if (monthStart != null) 'month_start': monthStart,
          if (monthEnd != null) 'month_end': monthEnd,
          'file': MultipartFile.fromBytes(bytes, filename: filename),
        });
        final response = await _dio.post('/expenses/import', data: form, options: _longRunning);
        return response.data;
      });

  /// Mark a statement line's description as "not a real transaction" (e.g.
  /// a mis-parsed summary field) — excluded from this import's remaining
  /// preview and every future import, without needing to be re-flagged.
  Future<void> ignoreDescription(String description) => _guard(() async {
        await _dio.post('/expenses/ignore-description', data: {'description': description});
      });

  // ── Carefree funds (v0.13.1; several per ledger from v0.13.3) ──
  /// Every Carefree fund of the ledger, oldest first.
  Future<List<dynamic>> getCarefreeFunds() => _guard(() async {
        final response = await _dio.get('/carefree/funds');
        return response.data as List<dynamic>;
      });

  Future<Map<String, dynamic>> createCarefree({required double monthlyAmount, String name = 'Carefree spending', String start = 'this_month'}) =>
      _guard(() async {
        final response = await _dio.post('/carefree/funds', data: {'name': name, 'monthly_amount': monthlyAmount, 'start': start});
        return Map<String, dynamic>.from(response.data);
      });

  /// A new monthly amount takes effect from the 1st of next month (the server says when).
  Future<Map<String, dynamic>> updateCarefree(int id, {String? name, double? monthlyAmount}) => _guard(() async {
        final response = await _dio.put('/carefree/funds/$id', data: {'name': ?name, 'monthly_amount': ?monthlyAmount});
        return Map<String, dynamic>.from(response.data);
      });

  Future<void> deleteCarefree(int id) => _guard(() async {
        await _dio.delete('/carefree/funds/$id');
      });

  /// The ledger's income streams with what each has left to set aside in [month] ("YYYY-MM"; this month when null). v0.16.0, month in v0.16.2.
  Future<List<dynamic>> getCarefreeStreams({String? month}) => _guard(() async {
        final response = await _dio.get('/carefree/streams', queryParameters: {'month': ?month});
        return response.data as List<dynamic>;
      });

  /// Money set aside for a fund from income streams, newest first.
  Future<List<dynamic>> getCarefreeAdditions(int fundId) => _guard(() async {
        final response = await _dio.get('/carefree/funds/$fundId/additions');
        return response.data as List<dynamic>;
      });

  /// Set money aside for a fund from an income stream: give [amount] dollars or a [percent] of what the stream brought in [month]
  /// ("YYYY-MM", this month or an earlier one; this month when null). It counts as an expense in the budget of the month it is added.
  /// [streamKind] is `source` (an income source) or `category` (an income category), as the stream list says.
  Future<Map<String, dynamic>> addCarefreeMoney(int fundId, {required String streamKind, required int streamId, double? amount, double? percent, String? note, String? month}) => _guard(() async {
        final response = await _dio.post('/carefree/funds/$fundId/additions', data: {
          'month': ?month,
          streamKind == 'category' ? 'income_category_id' : 'income_source_id': streamId,
          'amount': ?amount,
          'percent': ?percent,
          if (note != null && note.trim().isNotEmpty) 'note': note.trim(),
        });
        return response.data as Map<String, dynamic>;
      });

  Future<void> deleteCarefreeAddition(int fundId, int additionId) => _guard(() async {
        await _dio.delete('/carefree/funds/$fundId/additions/$additionId');
      });

  Future<List<dynamic>> getCarefreeTransactions(int id, {int limit = 100}) => _guard(() async {
        final response = await _dio.get('/carefree/funds/$id/transactions', queryParameters: {'limit': limit});
        return response.data;
      });

  Future<Map<String, dynamic>> addTransaction({
    required int accountId,
    required String date,
    required double amount,
    required String description,
    required String kind,
    int? categoryId,
    int? carefreeFundId,
  }) =>
      _guard(() async {
        final response = await _dio.post('/expenses/transactions', data: {
          'account_id': accountId,
          'date': date,
          'amount': amount,
          'description': description,
          'kind': kind,
          if (categoryId != null) 'category_id': categoryId,
          'carefree_fund_id': ?carefreeFundId,
        });
        return response.data;
      });

  Future<List<dynamic>> getTransactions({
    List<int>? accountIds,
    List<int>? categoryIds,
    String? kind,
    String? start,
    String? end,
    String? search,
    int? limit,
  }) =>
      _guard(() async {
        final qp = <String, dynamic>{};
        if (accountIds != null) qp['account_id'] = accountIds;
        if (categoryIds != null) qp['category_id'] = categoryIds;
        if (kind != null) qp['kind'] = kind;
        if (start != null) qp['start'] = start;
        if (end != null) qp['end'] = end;
        if (search != null) qp['search'] = search;
        if (limit != null) qp['limit'] = limit;
        final response = await _dio.get('/expenses/transactions', queryParameters: qp);
        return response.data;
      });

  Future<int> deleteTransactions(List<int> ids) => _guard(() async {
        final response = await _dio.delete('/expenses/transactions', data: {'ids': ids});
        return response.data['deleted'] as int;
      });

  /// Each card's balance and its payments, paired with the bank side.
  Future<Map<String, dynamic>> getCardPayments() => _guard(() async {
        final response = await _dio.get('/expenses/card-payments');
        return Map<String, dynamic>.from(response.data as Map);
      });

  Future<Map<String, dynamic>> updateTransaction(int id,
      {int? categoryId,
      String? kind,
      String? description,
      int? tripId,
      bool clearTrip = false,
      bool clearCategory = false,
      bool? isShared,
      double? othersShare,
      bool clearOthersShare = false,
      bool? shareWrittenOff,
      int? carefreeFundId,
      bool clearCarefree = false}) =>
      _guard(() async {
        final response = await _dio.patch('/expenses/transactions/$id', data: {
          if (categoryId != null) 'category_id': categoryId,
          if (kind != null) 'kind': kind,
          if (description != null) 'description': description,
          if (tripId != null) 'trip_id': tripId,
          if (clearTrip) 'clear_trip': true,
          if (clearCategory) 'clear_category': true,
          'is_shared': ?isShared,
          'others_share': ?othersShare,
          if (clearOthersShare) 'clear_others_share': true,
          'share_written_off': ?shareWrittenOff,
          'carefree_fund_id': ?carefreeFundId,
          if (clearCarefree) 'carefree': false,
        });
        return response.data;
      });

  /// Net-flow totals (income/expense/net — unaffected by [categoryIds]) plus
  /// spend-by-category and income-by-category breakdowns (narrowed by
  /// [categoryIds] when given — powers the multi-select pill filter).
  Future<Map<String, dynamic>> getExpenseSummary({
    List<int>? accountIds,
    List<int>? categoryIds,
    String? start,
    String? end,
  }) =>
      _guard(() async {
        final qp = <String, dynamic>{};
        if (accountIds != null) qp['account_id'] = accountIds;
        if (categoryIds != null) qp['category_id'] = categoryIds;
        if (start != null) qp['start'] = start;
        if (end != null) qp['end'] = end;
        final response = await _dio.get('/expenses/summary', queryParameters: qp);
        return response.data;
      });

  /// The Plaid categories found in the user's synced transactions (counts,
  /// sample merchants, current/suggested destination) — Auto-categorize screen.
  Future<Map<String, dynamic>> getPlaidCategoryGroups() => _guard(() async {
        final response = await _dio.get('/expenses/plaid-categories');
        return Map<String, dynamic>.from(response.data as Map);
      });

  /// Save Plaid-category -> own-category choices; files the matching
  /// uncategorized transactions (never overwriting an existing category).
  Future<Map<String, dynamic>> applyPlaidCategoryChoices(List<Map<String, dynamic>> choices) =>
      _guard(() async {
        final response = await _dio.post('/expenses/plaid-categories', data: {'choices': choices});
        return Map<String, dynamic>.from(response.data as Map);
      });

  Future<List<dynamic>> getCategories({String? kind}) => _guard(() async {
        final qp = <String, dynamic>{};
        if (kind != null) qp['kind'] = kind;
        final response = await _dio.get('/expenses/categories', queryParameters: qp);
        return response.data;
      });

  /// The merchant-pattern rules core.categorize checks — seeded and
  /// learned-from-correction alike — for the Category rules screen.
  // ── rename rules (v0.10.3) ──────────────────────────────────────────────

  Future<List<dynamic>> getDescriptionRules() => _guard(() async {
        final response = await _dio.get('/expenses/description-rules');
        return response.data;
      });

  /// How many existing transactions a match text would rename: {count, samples}.
  Future<Map<String, dynamic>> previewDescriptionRule(String matchText) => _guard(() async {
        final response = await _dio.get('/expenses/description-rules/preview', queryParameters: {'match_text': matchText});
        return response.data;
      });

  /// A 409 (DioException) means overlapping rules; its `detail.conflicts` lists them — retry with
  /// [replaceConflicts] to delete them.
  Future<Map<String, dynamic>> createDescriptionRule({
    required String matchText,
    required String newName,
    int? categoryId,
    bool applyToExisting = false,
    bool replaceConflicts = false,
  }) =>
      _guard(() async {
        final response = await _dio.post('/expenses/description-rules', data: {
          'match_text': matchText,
          'new_name': newName,
          'category_id': categoryId,
          'apply_to_existing': applyToExisting,
          'replace_conflicts': replaceConflicts,
        });
        return response.data;
      });

  Future<Map<String, dynamic>> updateDescriptionRule(
    int ruleId, {
    String? matchText,
    String? newName,
    int? categoryId,
    bool clearCategory = false,
    bool applyToExisting = false,
    bool replaceConflicts = false,
  }) =>
      _guard(() async {
        final response = await _dio.put('/expenses/description-rules/$ruleId', data: {
          'match_text': matchText,
          'new_name': newName,
          'category_id': categoryId,
          'clear_category': clearCategory,
          'apply_to_existing': applyToExisting,
          'replace_conflicts': replaceConflicts,
        });
        return response.data;
      });

  Future<void> deleteDescriptionRule(int ruleId) => _guard(() async {
        await _dio.delete('/expenses/description-rules/$ruleId');
      });

  // ── readable names (v0.13.0) ────────────────────────────────────────────

  /// How many existing transactions would get a readable name: {count, examples: [{from, to, count}]}. Writes nothing.
  Future<Map<String, dynamic>> previewTidyNames() => _guard(() async {
        final response = await _dio.get('/expenses/tidy-names/preview');
        return response.data;
      });

  /// Give the existing, untouched transactions a readable name. Returns how many changed.
  Future<int> tidyNames() => _guard(() async {
        final response = await _dio.post('/expenses/tidy-names');
        return (response.data['renamed'] as num).toInt();
      });

  /// The rename rules that match this transaction's original wording.
  Future<List<dynamic>> getTransactionRules(int transactionId) => _guard(() async {
        final response = await _dio.get('/expenses/transactions/$transactionId/rules');
        return response.data;
      });

  Future<List<dynamic>> getCategoryRules() => _guard(() async {
        final response = await _dio.get('/expenses/category-rules');
        return response.data;
      });

  Future<Map<String, dynamic>> createCategoryRule({required String pattern, required int categoryId}) =>
      _guard(() async {
        final response = await _dio.post('/expenses/category-rules', data: {
          'pattern': pattern, 'category_id': categoryId,
        });
        return response.data;
      });

  Future<Map<String, dynamic>> updateCategoryRule(int ruleId, {String? pattern, int? categoryId}) =>
      _guard(() async {
        final response = await _dio.put('/expenses/category-rules/$ruleId', data: {
          if (pattern != null) 'pattern': pattern,
          if (categoryId != null) 'category_id': categoryId,
        });
        return response.data;
      });

  Future<void> deleteCategoryRule(int ruleId) => _guard(() async {
        await _dio.delete('/expenses/category-rules/$ruleId');
      });

  /// Every budget category (e.g. "Food", rolling up Groceries/Eating Out/
  /// Food Delivery) with this calendar month's spend and a limit where set,
  /// plus `unassigned_categories` — expense categories not yet grouped into
  /// one. [accountIds] narrows the spend scope the same way it does on the
  /// transaction list.
  Future<Map<String, dynamic>> getBudgets({List<int>? accountIds}) => _guard(() async {
        final response = await _dio.get('/expenses/budgets',
            queryParameters: {if (accountIds != null) 'account_id': accountIds});
        return response.data;
      });

  Future<Map<String, dynamic>> createBudgetCategory({
    required String name,
    String? icon,
    String? color,
    double? monthlyLimit,
    required List<int> categoryIds,
    String? expenseType,
  }) =>
      _guard(() async {
        final response = await _dio.post('/expenses/budgets', data: {
          'name': name,
          if (icon != null) 'icon': icon,
          if (color != null) 'color': color,
          if (monthlyLimit != null) 'monthly_limit': monthlyLimit,
          'category_ids': categoryIds,
          if (expenseType != null) 'expense_type': expenseType,
        });
        return Map<String, dynamic>.from(response.data as Map);
      });

  /// Partial update — omit a field to leave it unchanged. `categoryIds`,
  /// when given, REPLACES the full member set (not a merge). The limit and
  /// member set apply from [effectiveMonth] ('YYYY-MM', default this month)
  /// for [scope] 'this_month' (only that month) or 'onwards'.
  Future<Map<String, dynamic>> updateBudgetCategory(
    int budgetCategoryId, {
    String? name,
    String? icon,
    String? color,
    double? monthlyLimit,
    List<int>? categoryIds,
    bool clearLimit = false,
    String? expenseType,
    bool clearExpenseType = false,
    String? effectiveMonth,
    String scope = 'onwards',
  }) =>
      _guard(() async {
        final response = await _dio.put('/expenses/budgets/$budgetCategoryId', data: {
          'scope': scope,
          if (effectiveMonth != null) 'effective_month': effectiveMonth,
          if (expenseType != null) 'expense_type': expenseType,
          if (clearExpenseType) 'clear_expense_type': true,
          if (name != null) 'name': name,
          if (icon != null) 'icon': icon,
          if (color != null) 'color': color,
          if (monthlyLimit != null) 'monthly_limit': monthlyLimit,
          if (categoryIds != null) 'category_ids': categoryIds,
          if (clearLimit) 'clear_limit': true,
        });
        return Map<String, dynamic>.from(response.data as Map);
      });

  Future<void> deleteBudgetCategory(int budgetCategoryId) => _guard(() async {
        await _dio.delete('/expenses/budgets/$budgetCategoryId');
      });

  /// The budget-vs-actual table. [view] 'month' = one calendar [month]
  /// ('YYYY-MM', default this month); 'year' = the ledger's budget year
  /// containing [month], measured up to and including it.
  Future<Map<String, dynamic>> getBudgetSnapshot({String? month, String view = 'month'}) =>
      _guard(() async {
        final response = await _dio.get('/expenses/budgets/snapshot',
            queryParameters: {if (month != null) 'month': month, 'view': view});
        return Map<String, dynamic>.from(response.data as Map);
      });

  /// The Money Map (v0.12.0): where one period's money went (`layers`, the donut) and each budget category against its budget (`bars`).
  /// [period] is 'month' (default; [month] 'YYYY-MM'), 'ytd' or 'year' ([year] is the calendar year the budget year starts in).
  Future<Map<String, dynamic>> getMoneyMap({String period = 'month', String? month, int? year}) => _guard(() async {
        final response = await _dio.get('/moneymap', queryParameters: {
          'period': period,
          'month': ?month,
          'year': ?year,
        });
        return Map<String, dynamic>.from(response.data as Map);
      });

  /// What has been repaid on a shared expense, what others still owe and its status (open, partly, settled, written_off).
  Future<Map<String, dynamic>> getExpenseRepayments(int expenseId) => _guard(() async {
        final response = await _dio.get('/repayments/expense/$expenseId');
        return Map<String, dynamic>.from(response.data as Map);
      });

  /// Which expenses a credit (a payment received) has been matched to, and how much of it is still unmatched.
  Future<Map<String, dynamic>> getCreditRepayments(int creditId) => _guard(() async {
        final response = await _dio.get('/repayments/credit/$creditId');
        return Map<String, dynamic>.from(response.data as Map);
      });

  /// Open shared expenses a credit could repay: `open_expenses`, the `exact` matches and `combos` that add up to it. Proposals only.
  Future<Map<String, dynamic>> getRepaymentSuggestions(int creditId) => _guard(() async {
        final response = await _dio.get('/repayments/credit/$creditId/suggestions');
        return Map<String, dynamic>.from(response.data as Map);
      });

  /// Recent credits (payments received) that still have money left to match, each with `unallocated`.
  Future<List<dynamic>> getOpenCredits() => _guard(() async {
        final response = await _dio.get('/repayments/credits/open');
        return response.data as List<dynamic>;
      });

  /// Matches [amount] of a credit to a shared expense (flagging the expense shared). Re-sending the same pair sets the amount. Leave
  /// [amount] out to match as much as fits (the server takes the smaller of what the payment has left and what the expense expects back).
  Future<Map<String, dynamic>> createRepayment({required int expenseId, required int creditId, double? amount}) => _guard(() async {
        final response = await _dio.post('/repayments', data: {'expense_id': expenseId, 'credit_id': creditId, 'amount': ?amount});
        return Map<String, dynamic>.from(response.data as Map);
      });

  Future<Map<String, dynamic>> deleteRepayment(int repaymentId) => _guard(() async {
        final response = await _dio.delete('/repayments/$repaymentId');
        return Map<String, dynamic>.from(response.data as Map);
      });

  // ── Non-monthly expenses (v0.14.0): spread a charge over the months it covers ──

  /// The plan of a spread expense (monthly share, progress, per-month schedule). 404 when the charge is not spread.
  Future<Map<String, dynamic>> getSpread(int transactionId) => _guard(() async {
        final response = await _dio.get('/spreads/$transactionId');
        return Map<String, dynamic>.from(response.data as Map);
      });

  /// Spreads an expense over [months] (2 to 60) months from [startMonth] ('YYYY-MM'), or changes an existing spread.
  Future<Map<String, dynamic>> setSpread(int transactionId, {required String startMonth, required int months}) => _guard(() async {
        final response = await _dio.put('/spreads/$transactionId', data: {'start_month': startMonth, 'months': months});
        return Map<String, dynamic>.from(response.data as Map);
      });

  /// Stops spreading: the whole charge counts in the month it was paid again.
  Future<void> removeSpread(int transactionId) => _guard(() async {
        await _dio.delete('/spreads/$transactionId');
      });

  /// Spread charges a credit could be a refund of (`suggestions`, each with `exact`/`same_merchant`). Proposals only.
  Future<Map<String, dynamic>> getRefundSuggestions(int creditId) => _guard(() async {
        final response = await _dio.get('/spreads/refund-suggestions/$creditId');
        return Map<String, dynamic>.from(response.data as Map);
      });

  /// Matches a credit as a refund of a spread charge; the spread shrinks to what was not refunded, in every month.
  Future<Map<String, dynamic>> matchSpreadRefund(int transactionId, {required int creditId, double? amount}) => _guard(() async {
        final response = await _dio.post('/spreads/$transactionId/refund', data: {'credit_id': creditId, 'amount': ?amount});
        return Map<String, dynamic>.from(response.data as Map);
      });

  // ── Invest tab (v0.14.0): Savings, Retirement, money flow ──

  /// Savings in two groups (`cash` = HYSA & cash, `invest`), each with `total` and `items`, plus `to_decide`, `moved`, `earned`, `rule`.
  /// Which Invest sections have something in them: {savings: bool, retirement: bool}.
  Future<Map<String, dynamic>> getInvestSections() => _guard(() async {
        final response = await _dio.get('/invest/sections');
        return Map<String, dynamic>.from(response.data as Map);
      });

  Future<Map<String, dynamic>> getSavings() => _guard(() async {
        final response = await _dio.get('/invest/savings');
        return Map<String, dynamic>.from(response.data as Map);
      });

  /// Tags an account (no [ticker]) or one position with a group: cash | invest | retirement | hidden; [group] null removes the tag.
  Future<void> setInvestTag({required int accountId, String? ticker, String? group, String? kind}) => _guard(() async {
        await _dio.put('/invest/tags', data: {'account_id': accountId, 'ticker': ?ticker, 'group': group, 'kind': ?kind});
      });

  /// What happens to a new money-market-like holding: 'ask' or 'cash'.
  Future<void> setInvestRule(String newHoldings) => _guard(() async {
        await _dio.put('/invest/rules', data: {'new_holdings': newHoldings});
      });

  /// Retirement accounts with what was put in and the growth, for a period: 'l' (since linked) or 'y2026'-style.
  Future<Map<String, dynamic>> getRetirement({String? period}) => _guard(() async {
        final response = await _dio.get('/invest/retirement', queryParameters: {'period': ?period});
        return Map<String, dynamic>.from(response.data as Map);
      });

  /// Saves what the member typed for a retirement account and year. Only the given values change; pass [clear] names to remove one.
  Future<void> setRetirementAnchor({required int accountId, required int year, double? startBalance, double? contributions, List<String> clear = const []}) => _guard(() async {
        final body = <String, dynamic>{'account_id': accountId, 'year': year};
        if (startBalance != null) body['start_balance'] = startBalance;
        if (contributions != null) body['contributions'] = contributions;
        for (final k in clear) {
          body[k] = null; // an explicit null clears that value on the server
        }
        await _dio.put('/invest/retirement/anchors', data: body);
      });

  /// Room left to contribute per IRS limit, for a tax [year] (the server picks this year when null).
  Future<Map<String, dynamic>> getContributionLimits({int? year}) => _guard(() async {
        final response = await _dio.get('/invest/limits', queryParameters: {'year': ?year});
        return Map<String, dynamic>.from(response.data as Map);
      });

  /// Age band and HSA cover, which the limits depend on.
  Future<void> setContributionProfile({String? ageBand, bool? hsaFamily}) => _guard(() async {
        await _dio.put('/invest/limits/profile', data: {'age_band': ?ageBand, 'hsa_family': ?hsaFamily});
      });

  /// The year-to-date figure typed for an account; null goes back to what the bank reported.
  Future<void> setContribution({required int accountId, required int year, double? contributed}) => _guard(() async {
        await _dio.put('/invest/limits/accounts', data: {'account_id': accountId, 'year': year, 'contributed': contributed});
      });

  /// Asks for a limit card for an account nothing has gone into.
  Future<void> showContributionLimit({required int accountId, required int year}) => _guard(() async {
        await _dio.put('/invest/limits/accounts', data: {'account_id': accountId, 'year': year, 'show': true});
      });

  /// Corrects a limit the app ships with; null restores it.
  Future<void> setContributionFigure({required int year, required String key, double? amount}) => _guard(() async {
        await _dio.put('/invest/limits/figures', data: {'year': year, 'key': key, 'amount': amount});
      });

  /// Money flow: confirmed moves from checking to a brokerage with what was bought and what is still cash, plus suggestions to confirm.
  Future<Map<String, dynamic>> getMoneyFlow() => _guard(() async {
        final response = await _dio.get('/invest/flow');
        return Map<String, dynamic>.from(response.data as Map);
      });

  /// Confirms that a bank payment and a brokerage deposit are the same money.
  Future<void> confirmBrokerageTransfer({required int outTxnId, required int invTxnId}) => _guard(() async {
        await _dio.post('/invest/flow/links', data: {'out_txn_id': outTxnId, 'inv_txn_id': invTxnId});
      });

  /// Confirms that money out of one bank account and money into another are the same move.
  Future<void> confirmBankTransfer({required int outTxnId, required int inTxnId}) => _guard(() async {
        await _dio.post('/invest/transfers/links', data: {'out_txn_id': outTxnId, 'in_txn_id': inTxnId});
      });

  /// Never propose this pair again.
  Future<void> rejectTransfer({required int outTxnId, int? inTxnId, int? invTxnId}) => _guard(() async {
        await _dio.post('/invest/transfers/reject', data: {'out_txn_id': outTxnId, 'in_txn_id': ?inTxnId, 'inv_txn_id': ?invTxnId});
      });

  /// Undoes a confirmed move (the bank lines go back to what they were).
  Future<void> unlinkTransfer(int linkId) => _guard(() async {
        await _dio.delete('/invest/transfers/links/$linkId');
      });

  /// The Recurring & spread screen: what can be counted on each month (recurring + spread shares), the spread plans, charges found
  /// but not yet spread, and what renews soon.
  Future<Map<String, dynamic>> getSpreadOverview() => _guard(() async {
        final response = await _dio.get('/spreads/overview');
        return Map<String, dynamic>.from(response.data as Map);
      });

  /// Sets a budget category's amount for one or more months. Each entry is
  /// {month: 'YYYY-MM', amount: num?, scope: 'this_month' | 'onwards'} —
  /// a null/0 amount means "not set".
  Future<void> setBudgetAmounts(int budgetCategoryId, List<Map<String, dynamic>> entries) =>
      _guard(() async {
        await _dio.put('/expenses/budgets/$budgetCategoryId/amounts', data: {'entries': entries});
      });

  /// The ACTIVE ledger's settings: its members and `budget_year_start_month` (1 = Jan-Dec, 7 = Jul-Jun).
  Future<Map<String, dynamic>> getLedger() => _guard(() async {
        final response = await _dio.get('/expenses/ledger');
        return Map<String, dynamic>.from(response.data as Map);
      });

  Future<Map<String, dynamic>> updateLedger({int? budgetYearStartMonth}) => _guard(() async {
        final response = await _dio.put('/expenses/ledger', data: {
          if (budgetYearStartMonth != null) 'budget_year_start_month': budgetYearStartMonth,
        });
        return Map<String, dynamic>.from(response.data as Map);
      });

  /// The bucket trip spend is deducted from (`linked`, with its live
  /// post-deduction balance) and every bucket that could be linked.
  Future<Map<String, dynamic>> getTripBucket() => _guard(() async {
        final response = await _dio.get('/expenses/ledger/trip-bucket');
        return Map<String, dynamic>.from(response.data as Map);
      });

  /// What linking [bucketId] (or unlinking, when null) would do to the
  /// bucket's balance — nothing is changed.
  Future<Map<String, dynamic>> previewTripBucket({int? bucketId}) => _guard(() async {
        final response = await _dio.get('/expenses/ledger/trip-bucket/preview',
            queryParameters: {if (bucketId != null) 'bucket_id': bucketId});
        return Map<String, dynamic>.from(response.data as Map);
      });

  /// Links [bucketId] (deducting ALL existing trip spend from it now) or,
  /// when null, unlinks (refunding everything that was deducted).
  Future<Map<String, dynamic>> setTripBucket(int? bucketId) => _guard(() async {
        final response = await _dio.put('/expenses/ledger/trip-bucket', data: {'bucket_id': bucketId});
        return Map<String, dynamic>.from(response.data as Map);
      });

  // -- Ledgers (v0.10.2) ---------------------------------------------------
  // A ledger owns everything financial; the app works inside ONE of the
  // caller's ledgers at a time (X-Ledger-Id) and the user switches between them.

  /// `{ledgers: [{id, name, is_default}], active_ledger_id, pending_requests}`.
  /// An empty `ledgers` list means "not part of any ledger yet".
  Future<Map<String, dynamic>> getLedgers() => _guard(() async {
        final response = await _dio.get('/ledgers');
        return Map<String, dynamic>.from(response.data as Map);
      });

  /// Remember [ledgerId] as the one to open next time (the header still decides each request).
  Future<void> activateLedger(int ledgerId) => _guard(() async {
        await _dio.post('/ledgers/$ledgerId/activate');
      });

  /// Ledger names a user who is in no ledger can ask to join (id + name only).
  Future<List<dynamic>> getRequestableLedgers() => _guard(() async {
        final response = await _dio.get('/ledgers/requestable');
        return response.data as List<dynamic>;
      });

  Future<void> requestToJoinLedger(int ledgerId) => _guard(() async {
        await _dio.post('/ledgers/$ledgerId/join-requests');
      });

  // -- Ledger admin (instance admin only) -----------------------------------

  Future<List<dynamic>> adminListLedgers() => _guard(() async {
        final response = await _dio.get('/admin/ledgers');
        return response.data as List<dynamic>;
      });

  Future<Map<String, dynamic>> adminCreateLedger(String name) => _guard(() async {
        final response = await _dio.post('/admin/ledgers', data: {'name': name});
        return Map<String, dynamic>.from(response.data as Map);
      });

  Future<void> adminRenameLedger(int ledgerId, String name) => _guard(() async {
        await _dio.patch('/admin/ledgers/$ledgerId', data: {'name': name});
      });

  /// Deletes the ledger AND everything in it; [confirmName] must be its exact name.
  Future<void> adminDeleteLedger(int ledgerId, String confirmName) => _guard(() async {
        await _dio.delete('/admin/ledgers/$ledgerId', data: {'confirm_name': confirmName});
      });

  Future<void> adminAddLedgerMember(int ledgerId, int userId) => _guard(() async {
        await _dio.post('/admin/ledgers/$ledgerId/members', data: {'user_id': userId});
      });

  Future<void> adminRemoveLedgerMember(int ledgerId, int userId) => _guard(() async {
        await _dio.delete('/admin/ledgers/$ledgerId/members/$userId');
      });

  Future<void> adminAssignLedgerPlaid(int ledgerId, int? credentialId) => _guard(() async {
        await _dio.put('/admin/ledgers/$ledgerId/plaid-credential', data: {'credential_id': credentialId});
      });

  Future<List<dynamic>> adminListJoinRequests() => _guard(() async {
        final response = await _dio.get('/admin/join-requests');
        return response.data as List<dynamic>;
      });

  Future<void> adminResolveJoinRequest(int requestId, {required bool approve}) => _guard(() async {
        await _dio.post('/admin/join-requests/$requestId/${approve ? 'approve' : 'deny'}');
      });

  // -- Plaid credential sets (instance admin only; secrets never come back) --

  Future<List<dynamic>> adminListPlaidCredentials() => _guard(() async {
        final response = await _dio.get('/admin/plaid-credentials');
        return response.data as List<dynamic>;
      });

  Future<Map<String, dynamic>> adminCreatePlaidCredential({
    required String name,
    required String clientId,
    required String secret,
    required String env,
  }) =>
      _guard(() async {
        final response = await _dio.post('/admin/plaid-credentials',
            data: {'name': name, 'client_id': clientId, 'secret': secret, 'env': env});
        return Map<String, dynamic>.from(response.data as Map);
      });

  /// Partial update — omit a field to leave it unchanged (a blank secret keeps the stored one).
  Future<void> adminUpdatePlaidCredential(int id, {String? name, String? clientId, String? secret, String? env}) =>
      _guard(() async {
        await _dio.patch('/admin/plaid-credentials/$id', data: {
          if (name != null) 'name': name,
          if (clientId != null) 'client_id': clientId,
          if (secret != null) 'secret': secret,
          if (env != null) 'env': env,
        });
      });

  Future<void> adminDeletePlaidCredential(int id) => _guard(() async {
        await _dio.delete('/admin/plaid-credentials/$id');
      });

  /// The Plaid keys kept in docker compose: `state` is none | locked | ready (never the secret).
  Future<Map<String, dynamic>> adminPlaidInstance() => _guard(() async {
        final response = await _dio.get('/admin/plaid-instance');
        return Map<String, dynamic>.from(response.data as Map);
      });

  /// Opens the passphrase-locked compose secret until the server next restarts.
  Future<Map<String, dynamic>> adminUnlockPlaidInstance(String passphrase) => _guard(() async {
        final response = await _dio.post('/admin/plaid-instance/unlock', data: {'passphrase': passphrase});
        return Map<String, dynamic>.from(response.data as Map);
      });

  /// Hands the single admin role to [userId]; the caller becomes a regular user.
  Future<Map<String, dynamic>> adminTransferAdmin(int userId) => _guard(() async {
        final response = await _dio.post('/auth/admin/transfer', data: {'user_id': userId});
        return Map<String, dynamic>.from(response.data as Map);
      });

  /// Subscriptions and bills detected from the user's own transaction
  /// history (same merchant, a consistent amount, a regular interval).
  Future<List<dynamic>> getRecurring({String kind = 'expense'}) => _guard(() async {
        final response = await _dio.get('/expenses/recurring', queryParameters: {'kind': kind});
        return response.data;
      });

  /// Marks a detected merchant as not actually recurring (a false match) so
  /// it stops appearing; idempotent.
  Future<void> dismissRecurring(String merchantNormalized, {String kind = 'expense'}) => _guard(() async {
        await _dio.post('/expenses/recurring/dismiss', data: {
          'merchant_normalized': merchantNormalized, 'kind': kind,
        });
      });

  Map<String, dynamic> _exportParams({
    List<int>? accountIds,
    List<int>? categoryIds,
    String? kind,
    String? start,
    String? end,
    String? search,
  }) =>
      {
        if (accountIds != null) 'account_id': accountIds,
        if (categoryIds != null) 'category_id': categoryIds,
        if (kind != null) 'kind': kind,
        if (start != null) 'start': start,
        if (end != null) 'end': end,
        if (search != null) 'search': search,
      };

  /// How many transactions the given filters would export — shown before
  /// the user commits to downloading.
  Future<int> getExportCount({
    List<int>? accountIds,
    List<int>? categoryIds,
    String? kind,
    String? start,
    String? end,
  }) =>
      _guard(() async {
        final response = await _dio.get('/expenses/export/count',
            queryParameters: _exportParams(accountIds: accountIds, categoryIds: categoryIds, kind: kind, start: start, end: end));
        return (response.data['count'] as num).toInt();
      });

  /// The CSV text itself — the caller saves it with [saveTextFile].
  Future<String> exportTransactionsCsv({
    List<int>? accountIds,
    List<int>? categoryIds,
    String? kind,
    String? start,
    String? end,
  }) =>
      _guard(() async {
        final response = await _dio.get<String>('/expenses/export',
            queryParameters: _exportParams(accountIds: accountIds, categoryIds: categoryIds, kind: kind, start: start, end: end),
            options: Options(responseType: ResponseType.plain));
        return response.data ?? '';
      });

  Future<Map<String, dynamic>> createCategory(String name, String kind, {String? color}) =>
      _guard(() async {
        final response = await _dio.post('/expenses/categories', data: {
          'name': name,
          'kind': kind,
          if (color != null) 'color': color,
        });
        return response.data;
      });

  // -------------------------------------------------------------------------
  // Trips
  // -------------------------------------------------------------------------

  Future<List<dynamic>> getTrips() => _guard(() async {
        final response = await _dio.get('/trips');
        return response.data;
      });

  Future<Map<String, dynamic>> createTrip({
    required String name,
    String? location,
    required String startDate,
    required String endDate,
    required List<int> accountIds,
  }) =>
      _guard(() async {
        final response = await _dio.post('/trips', data: {
          'name': name,
          if (location != null) 'location': location,
          'start_date': startDate,
          'end_date': endDate,
          'account_ids': accountIds,
        });
        return response.data;
      });

  Future<Map<String, dynamic>> getTripDetail(int id) => _guard(() async {
        final response = await _dio.get('/trips/$id');
        return response.data;
      });

  Future<Map<String, dynamic>> updateTrip(
    int id, {
    String? name,
    String? location,
    String? startDate,
    String? endDate,
    List<int>? accountIds,
  }) =>
      _guard(() async {
        final response = await _dio.put('/trips/$id', data: {
          if (name != null) 'name': name,
          if (location != null) 'location': location,
          if (startDate != null) 'start_date': startDate,
          if (endDate != null) 'end_date': endDate,
          if (accountIds != null) 'account_ids': accountIds,
        });
        return response.data;
      });

  Future<void> deleteTrip(int id) => _guard(() async {
        await _dio.delete('/trips/$id');
      });

  /// Candidate pool for the trip detail screen's "+ Add transaction" picker:
  /// transactions on one of the trip's own accounts, in its date range, not
  /// already tagged to any trip.
  ///
  /// Defaults to the trip's dates ±3 days; [start]/[end] (yyyy-MM-dd) widen
  /// it; [search] matches description/category across ALL dates on the trip's
  /// accounts (for a flight or hotel booked weeks before the trip).
  Future<List<dynamic>> getTripCandidateTransactions(
    int tripId, {
    String? start,
    String? end,
    String? search,
    List<int>? accountIds,
  }) =>
      _guard(() async {
        final response = await _dio.get('/trips/$tripId/candidate-transactions', queryParameters: {
          if (start != null) 'start': start,
          if (end != null) 'end': end,
          if (search != null && search.isNotEmpty) 'search': search,
          if (accountIds != null) 'account_ids': accountIds,
        });
        return response.data;
      });

  // -------------------------------------------------------------------------
  // Plaid — bank-linked expense accounts
  // -------------------------------------------------------------------------

  /// [itemId] given → an update-mode token that adds investments to an
  /// already-linked bank (no new connection used); omitted → a normal
  /// new-bank Link token.
  /// [purpose] is 'expenses' (checking/cards) or 'investments'
  /// (brokerage/401k/IRA) — what's being connected.
  Future<String> createPlaidLinkToken({int? itemId, String purpose = 'expenses'}) => _guard(() async {
        final response = await _dio.post(
          '/plaid/create_link_token',
          queryParameters: {if (itemId != null) 'item_id': itemId, 'purpose': purpose},
        );
        return response.data['link_token'] as String;
      });

  /// Exchanges a public token from a completed Plaid Link session and
  /// persists the resulting Item. Returns the new item's local id + details.
  Future<Map<String, dynamic>> exchangePlaidPublicToken(
    String publicToken, {
    String? institutionId,
    String? institutionName,
    String purpose = 'expenses',
  }) =>
      _guard(() async {
        final response = await _dio.post('/plaid/exchange_public_token', data: {
          'public_token': publicToken,
          'purpose': purpose,
          if (institutionId != null) 'institution_id': institutionId,
          if (institutionName != null) 'institution_name': institutionName,
        });
        return response.data['item'] as Map<String, dynamic>;
      });

  Future<List<dynamic>> getPlaidItems() => _guard(() async {
        final response = await _dio.get('/plaid/items');
        return response.data;
      });

  /// Accounts Plaid reports under this item, not yet added to MoneyMan —
  /// powers the account-selection checklist after linking.
  Future<List<dynamic>> getPlaidItemAccounts(int itemId) => _guard(() async {
        final response = await _dio.get('/plaid/items/$itemId/accounts');
        return response.data;
      });

  /// Commits the checked accounts as local, Plaid-linked expense accounts.
  ///
  /// [adopt] maps a new Plaid account id to an existing local account it takes over (re-linking a bank whose old connection is gone):
  /// the account keeps its history and the first sync skips transactions already stored.
  Future<List<dynamic>> commitPlaidAccounts(int itemId, List<String> plaidAccountIds, {Map<String, int>? adopt}) =>
      _guard(() async {
        final response = await _dio.post('/plaid/items/$itemId/accounts',
            data: {'plaid_account_ids': plaidAccountIds, if (adopt != null && adopt.isNotEmpty) 'adopt': adopt});
        return response.data;
      });

  /// "Try again now": brings the bank up to date and returns its state. Never an error for bank trouble: the answer is the state.
  Future<Map<String, dynamic>> checkPlaidItem(int itemId) => _guard(() async {
        final response = await _postLong('/plaid/items/$itemId/check');
        return response.data;
      });

  /// A Link update-mode token for this bank: the member signs in again and the SAME connection recovers (no new one is used).
  Future<String> createPlaidRepairToken(int itemId) => _guard(() async {
        final response = await _dio.post('/plaid/items/$itemId/repair-link-token');
        return response.data['link_token'] as String;
      });

  /// Tells the server the repair finished: it verifies, syncs at once and returns the bank's new state.
  Future<Map<String, dynamic>> plaidItemRepaired(int itemId) => _guard(() async {
        final response = await _postLong('/plaid/items/$itemId/repaired');
        return response.data;
      });

  /// What happened to this bank, newest first (changes only).
  Future<List<dynamic>> getPlaidItemEvents(int itemId) => _guard(() async {
        final response = await _dio.get('/plaid/items/$itemId/events');
        return response.data;
      });

  /// "Sync now" — pulls new/changed transactions since the last sync.
  Future<Map<String, dynamic>> syncPlaidItem(int itemId) => _guard(() async {
        final response = await _postLong('/plaid/items/$itemId/sync');
        return response.data;
      });

  /// "Ask the bank to re-check": Plaid is asked to go to the bank now, the server syncs at once and again by itself a minute or so
  /// later. Returns the sync counts plus `asked` (Plaid accepted), `note` (why not) and `follow_up_seconds`.
  Future<Map<String, dynamic>> recheckPlaidItem(int itemId) => _guard(() async {
        final response = await _postLong('/plaid/items/$itemId/recheck');
        return response.data;
      });

  /// Re-fetches an expense bank's history once so already-synced,
  /// uncategorized transactions pick up Plaid's categories. Never overwrites
  /// a category that's already set.
  Future<Map<String, dynamic>> rescanPlaidCategories(int itemId) => _guard(() async {
        final response = await _postLong('/plaid/items/$itemId/rescan-categories');
        return response.data;
      });

  /// Disconnects a linked bank. Its accounts/transaction history are kept,
  /// read-only — this stops future syncing, it does not delete anything.
  Future<Map<String, dynamic>> disconnectPlaidItem(int itemId) => _guard(() async {
        final response = await _dio.delete('/plaid/items/$itemId');
        return response.data;
      });

  // ── per-account syncing (v0.13.0) ───────────────────────────────────────
  // The ledger-wide Manual/Auto switch is gone: each bank-linked account is Synced or By hand on its own.

  /// Switch a bank-linked account to By hand. Instant and reversible; the bank link and history stay. Returns the account.
  Future<Map<String, dynamic>> pauseAccountSync(int accountId) => _guard(() async {
        final response = await _dio.post('/accounts/$accountId/sync/pause');
        return Map<String, dynamic>.from(response.data as Map);
      });

  /// What switching back to Synced would do: {since, incoming: [...], new_count, matches: [{typed, bank}]}. Writes nothing.
  Future<Map<String, dynamic>> previewAccountResume(int accountId) => _guard(() async {
        final response = await _dio.get('/accounts/$accountId/sync/resume-preview');
        return Map<String, dynamic>.from(response.data as Map);
      });

  /// Switch back to Synced. [decisions] maps a typed transaction's id to "merge" or "keep" (no entry = merge). Returns the account.
  Future<Map<String, dynamic>> resumeAccountSync(int accountId, {Map<int, String> decisions = const {}}) => _guard(() async {
        final response = await _dio.post('/accounts/$accountId/sync/resume', data: {
          'decisions': {for (final e in decisions.entries) '${e.key}': e.value},
        });
        return Map<String, dynamic>.from(response.data as Map);
      });

  /// NOTE: investments used to have their own manual/auto switch here too,
  /// mirroring the expense one — removed. Manual and Plaid-synced
  /// investment accounts always show together now, gated only per-account
  /// by whether that specific account is synced (see `is_plaid_synced` on
  /// each account from getInvestments()) — see account_scope_service.py.

  /// Auto (Plaid) investment metrics: allocation, dividends, net
  /// contributions — empty/zeroed when nothing is synced yet, never an
  /// error, so it's safe to always fetch alongside manual accounts.
  Future<Map<String, dynamic>> getInvestmentInsights() => _guard(() async {
        final response = await _dio.get('/investments/insights');
        return Map<String, dynamic>.from(response.data as Map);
      });

  /// Deposits/withdrawals for a HYSA carved out of a brokerage's cash sweep.
  Future<List<dynamic>> getAccountActivity(int accountId) => _guard(() async {
        final response = await _dio.get('/accounts/$accountId/activity');
        return response.data as List<dynamic>;
      });

  /// Whether Plaid Link will actually work right now for this user — a live
  /// check (attempts create_link_token) rather than only surfacing an error
  /// after a failed Link attempt.
  Future<Map<String, dynamic>> getPlaidConnectionStatus() => _guard(() async {
        final response = await _dio.get('/plaid/connection-status');
        return Map<String, dynamic>.from(response.data as Map);
      });

  // -------------------------------------------------------------------------
  // Auth
  // -------------------------------------------------------------------------

  /// Logs in with username/password. Returns the raw response body — either
  /// a token shape (`access_token`/`refresh_token`/`must_change_password`) or
  /// an MFA-challenge shape (`mfa_required: true`/`challenge_token`). Callers
  /// must check for the `mfa_required` key, not the status code, to tell them
  /// apart (the backend returns 200 for both).
  Future<Map<String, dynamic>> login(String username, String password) => _guard(() async {
        final response =
            await _dio.post('/auth/login', data: {'username': username, 'password': password});
        return Map<String, dynamic>.from(response.data as Map);
      });

  /// Completes an MFA challenge from [login] with a TOTP or recovery code.
  /// Returns the same token shape as a normal login.
  Future<Map<String, dynamic>> verifyMfaChallenge(String challengeToken, String totpCode) =>
      _guard(() async {
        final response = await _dio.post('/auth/login/mfa',
            data: {'challenge_token': challengeToken, 'totp_code': totpCode});
        return Map<String, dynamic>.from(response.data as Map);
      });

  /// Manually rotates the refresh token. Most 401s are handled transparently
  /// by the Dio interceptor — this is exposed for the startup "is my stored
  /// session still valid" check.
  Future<Map<String, dynamic>> refresh(String refreshToken) => _guard(() async {
        final response = await _dio.post('/auth/refresh', data: {'refresh_token': refreshToken});
        return Map<String, dynamic>.from(response.data as Map);
      });

  Future<void> logout(String refreshToken) => _guard(() async {
        await _dio.post('/auth/logout', data: {'refresh_token': refreshToken});
      });

  Future<Map<String, dynamic>> getMe() => _guard(() async {
        final response = await _dio.get('/auth/me');
        return Map<String, dynamic>.from(response.data as Map);
      });

  /// Changes the account's password. The server signs every OTHER device out; this device's own refresh token is sent along so
  /// this session stays signed in.
  Future<void> changePassword(String currentPassword, String newPassword) => _guard(() async {
        final keep = await AuthTokenStorage.getRefreshToken();
        await _dio.post('/auth/password', data: {
          'current_password': currentPassword,
          'new_password': newPassword,
          if (keep != null) 'keep_refresh_token': keep,
        });
      });

  /// Starts MFA enrollment. Returns `{provisioning_uri, recovery_codes}`.
  /// MFA isn't actually turned on until [confirmMfa] is called.
  Future<Map<String, dynamic>> enrollMfa() => _guard(() async {
        final response = await _dio.post('/auth/mfa/enroll');
        return Map<String, dynamic>.from(response.data as Map);
      });

  Future<void> confirmMfa(String totpCode) => _guard(() async {
        await _dio.post('/auth/mfa/confirm', data: {'totp_code': totpCode});
      });

  Future<void> disableMfa(String password) => _guard(() async {
        await _dio.post('/auth/mfa/disable', data: {'password': password});
      });

  // -- Admin user management (requires is_admin) ----------------------------

  /// Creates a new user. Omit [password] to have the backend generate one.
  /// Returns `{user, temp_password}` — the temp password is shown once.
  Future<Map<String, dynamic>> adminCreateUser({
    required String username,
    String? email,
    String? password,
    List<int>? ledgerIds,
  }) =>
      _guard(() async {
        final response = await _dio.post('/auth/admin/users', data: {
          'username': username,
          if (email != null) 'email': email,
          if (password != null) 'password': password,
          if (ledgerIds != null && ledgerIds.isNotEmpty) 'ledger_ids': ledgerIds,
        });
        return Map<String, dynamic>.from(response.data as Map);
      });

  Future<List<dynamic>> adminListUsers() => _guard(() async {
        final response = await _dio.get('/auth/admin/users');
        return response.data as List<dynamic>;
      });

  /// Updates a user's active status, or resets their password (returns
  /// a fresh `temp_password` in the response when [resetPassword] is true).
  /// The admin role is handed over with [adminTransferAdmin], not toggled.
  Future<Map<String, dynamic>> adminUpdateUser(
    int userId, {
    bool? isActive,
    bool resetPassword = false,
  }) =>
      _guard(() async {
        final response = await _dio.patch('/auth/admin/users/$userId', data: {
          if (isActive != null) 'is_active': isActive,
          if (resetPassword) 'reset_password': true,
        });
        return Map<String, dynamic>.from(response.data as Map);
      });

  // -- Invites: admin create/list/revoke, public lookup/accept -------------

  /// Generates a one-time invite link/token an admin shares (QR or copy).
  /// Returns `{token, deep_link, expires_at}`.
  Future<Map<String, dynamic>> adminCreateInvite({List<int>? ledgerIds, String? email}) => _guard(() async {
        final response = await _dio.post('/auth/admin/invites', data: {
          if (ledgerIds != null && ledgerIds.isNotEmpty) 'ledger_ids': ledgerIds,
          if (email != null && email.isNotEmpty) 'email': email,
        });
        return Map<String, dynamic>.from(response.data as Map);
      });

  Future<List<dynamic>> adminListInvites() => _guard(() async {
        final response = await _dio.get('/auth/admin/invites');
        return response.data as List<dynamic>;
      });

  Future<void> adminRevokeInvite(int inviteId) => _guard(() async {
        await _dio.delete('/auth/admin/invites/$inviteId');
      });

  /// Public — no auth required. Whether an invite token is still usable.
  Future<Map<String, dynamic>> getInviteStatus(String token) => _guard(() async {
        final response = await _dio.get('/auth/invites/$token');
        return Map<String, dynamic>.from(response.data as Map);
      });

  /// Public — no auth required. Redeems an invite token, creating the
  /// account with a self-chosen username/password. Returns the same token
  /// shape as [login] (auto-login on success).
  Future<Map<String, dynamic>> acceptInvite(String token, String username, String password) =>
      _guard(() async {
        final response = await _dio.post('/auth/invites/$token/accept',
            data: {'username': username, 'password': password});
        return Map<String, dynamic>.from(response.data as Map);
      });

  /// Public — no auth required. Always "succeeds" from the caller's point of
  /// view (the backend never reveals whether the email is registered).
  Future<void> forgotPassword(String email) => _guard(() async {
        await _dio.post('/auth/forgot-password', data: {'email': email});
      });

  Future<bool> getResetPasswordStatus(String token) => _guard(() async {
        final response = await _dio.get('/auth/reset-password/$token');
        return (response.data as Map)['valid'] == true;
      });

  /// Public — no auth required. Redeems a "forgot password" token, setting
  /// a new password and revoking every existing session for that account.
  Future<void> resetPassword(String token, String newPassword) => _guard(() async {
        await _dio.post('/auth/reset-password', data: {'token': token, 'new_password': newPassword});
      });

  // -- Admin: instance-wide email (SMTP) settings --

  Future<Map<String, dynamic>> getEmailSettings() => _guard(() async {
        final response = await _dio.get('/admin/email-settings');
        return Map<String, dynamic>.from(response.data as Map);
      });

  Future<Map<String, dynamic>> updateEmailSettings({
    required String smtpHost,
    required int smtpPort,
    required String smtpUsername,
    required String smtpPassword,
    required String smtpFromAddress,
    required String smtpEncryption,
  }) =>
      _guard(() async {
        final response = await _dio.put('/admin/email-settings', data: {
          'smtp_host': smtpHost,
          'smtp_port': smtpPort,
          'smtp_username': smtpUsername,
          'smtp_password': smtpPassword,
          'smtp_from_address': smtpFromAddress,
          'smtp_encryption': smtpEncryption,
        });
        return Map<String, dynamic>.from(response.data as Map);
      });

  Future<void> testEmailSettings(String to) => _guard(() async {
        await _dio.post('/admin/email-settings/test', data: {'to': to});
      });

  // -- Admin operations: health, logs, backups, restart (requires is_admin) --

  Future<Map<String, dynamic>> adminGetHealth() => _guard(() async {
        final response = await _dio.get('/admin/health');
        return Map<String, dynamic>.from(response.data as Map);
      });

  Future<List<String>> adminGetLogs({int lines = 200, String? level}) => _guard(() async {
        final response = await _dio.get('/admin/logs', queryParameters: {
          'lines': lines,
          if (level != null) 'level': level,
        });
        final data = Map<String, dynamic>.from(response.data as Map);
        return List<String>.from(data['lines'] as List);
      });

  Future<List<dynamic>> adminGetBackups() => _guard(() async {
        final response = await _dio.get('/admin/backups');
        return response.data as List<dynamic>;
      });

  Future<Map<String, dynamic>> adminCreateBackup() => _guard(() async {
        final response = await _postLong('/admin/backups');
        return Map<String, dynamic>.from(response.data as Map);
      });

  Future<Map<String, dynamic>> adminRestoreBackup(String filename) => _guard(() async {
        final response = await _postLong('/admin/backups/$filename/restore');
        return Map<String, dynamic>.from(response.data as Map);
      });

  /// The backend exits right after responding (docker-compose's
  /// `restart: unless-stopped` brings it back up), so this request itself
  /// commonly reads as a network error even on success — callers should treat
  /// "sent" as success and just poll /api/version afterward.
  Future<void> adminRestartBackend() => _guard(() async {
        await _dio.post('/admin/restart');
      });

  // -------------------------------------------------------------------------
  // Settings — Plaid status for the ACTIVE ledger (keys are admin-managed)
  // -------------------------------------------------------------------------

  Future<Map<String, dynamic>> getPlaidCredentialsStatus() => _guard(() async {
        final response = await _dio.get('/settings/plaid-credentials');
        return Map<String, dynamic>.from(response.data as Map);
      });
}
