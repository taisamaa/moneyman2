import 'package:frontend/services/api_service.dart';
import 'package:flutter_test/flutter_test.dart';

/// A stand-in for [ApiService] that answers from memory. Only the calls a test sets up work; anything else throws, so a screen that makes
/// a request the test did not expect fails loudly instead of silently reading nothing.
class FakeApi extends Fake implements ApiService {
  final List<String> calls = [];
  final Map<String, Object?> responses = {};
  final Set<String> failing = {};
  /// A specific error to throw for a call (for example a DioException with the server's message), instead of a generic Exception.
  final Map<String, Object> throwing = {};

  T _answer<T>(String name, [T? fallback]) {
    calls.add(name);
    if (throwing.containsKey(name)) throw throwing[name]!;
    if (failing.contains(name)) throw Exception('$name failed');
    if (responses.containsKey(name)) return responses[name] as T;
    if (fallback != null) return fallback;
    throw StateError('FakeApi: no response set up for $name');
  }

  int count(String name) => calls.where((c) => c == name).length;

  // ── Admin: Plaid keys ──
  @override
  Future<List<dynamic>> adminListPlaidCredentials() async => _answer('adminListPlaidCredentials');
  @override
  Future<Map<String, dynamic>> adminPlaidInstance() async => _answer('adminPlaidInstance');
  @override
  Future<Map<String, dynamic>> adminUnlockPlaidInstance(String passphrase) async => _answer('adminUnlockPlaidInstance');

  // ── Dashboard ──
  Map<String, dynamic>? savedLayout;
  @override
  Future<Map<String, dynamic>> getCardPayments() async => _answer('getCardPayments');
  @override
  Future<Map<String, dynamic>> getInvestSections() async => _answer('getInvestSections');

  @override
  Future<Map<String, dynamic>> getDashboardLayout() async => _answer('getDashboardLayout');
  @override
  Future<Map<String, dynamic>> saveDashboardLayout(List<Map<String, dynamic>> widgets) async {
    calls.add('saveDashboardLayout');
    if (failing.contains('saveDashboardLayout')) throw Exception('save failed');
    savedLayout = {'widgets': widgets, 'is_default': false};
    return savedLayout!;
  }

  @override
  Future<Map<String, dynamic>> resetDashboardLayout() async => _answer('resetDashboardLayout');
  @override
  Future<Map<String, dynamic>> getDashboardOverview() async => _answer('getDashboardOverview');
  @override
  Future<Map<String, dynamic>> getBudgets({List<int>? accountIds}) async => _answer('getBudgets');
  @override
  Future<List<dynamic>> getRecurring({String kind = 'expense'}) async => _answer('getRecurring:$kind');
  @override
  Future<List<dynamic>> getTransactions({
    List<int>? accountIds,
    List<int>? categoryIds,
    String? kind,
    String? start,
    String? end,
    String? search,
    int? limit,
  }) async =>
      _answer('getTransactions');
  @override
  Future<List<dynamic>> getInvestments({String range = 'ytd', String? start}) async => _answer('getInvestments');
  @override
  Future<List<dynamic>> getTrips() async => _answer('getTrips');

  // ── In-app update (v0.13.1) ──
  @override
  Future<Map<String, dynamic>> getAppUpdate() async => _answer('getAppUpdate');

  /// What the sheet asked to download, and what the fake writes: set [downloadFails] to make it throw.
  String? downloadedTo;
  bool downloadFails = false;
  @override
  Future<void> downloadAppUpdate(String savePath, void Function(double) onProgress) async {
    calls.add('downloadAppUpdate');
    if (downloadFails) throw Exception('download failed');
    downloadedTo = savePath;
    onProgress(0.5);
    onProgress(1);
  }

  /// What Add transaction last saved.
  Map<String, Object?>? addedTransaction;
  @override
  Future<Map<String, dynamic>> addTransaction({
    required int accountId,
    required String date,
    required double amount,
    required String description,
    required String kind,
    int? categoryId,
    int? carefreeFundId,
  }) async {
    calls.add('addTransaction');
    addedTransaction = {'accountId': accountId, 'amount': amount, 'description': description, 'kind': kind, 'carefreeFundId': carefreeFundId};
    return {'id': 1};
  }

  // ── Carefree funds (v0.13.4) ──
  /// The funds the screen will see: set `responses['getCarefreeFunds']` to a list of fund maps.
  @override
  Future<List<dynamic>> getCarefreeFunds() async {
    calls.add('getCarefreeFunds');
    if (failing.contains('getCarefreeFunds')) throw Exception('getCarefreeFunds failed');
    return (responses['getCarefreeFunds'] as List<dynamic>?) ?? <dynamic>[];
  }

  /// What the screen last sent when it made or changed a fund.
  Map<String, Object?>? carefreeSent;
  @override
  Future<Map<String, dynamic>> createCarefree({required double monthlyAmount, String name = 'Carefree spending', String start = 'this_month'}) async {
    calls.add('createCarefree');
    carefreeSent = {'monthlyAmount': monthlyAmount, 'name': name, 'start': start};
    if (throwing.containsKey('createCarefree')) throw throwing['createCarefree']!;
    return responses['createCarefreeResult'] as Map<String, dynamic>? ?? {};
  }

  @override
  Future<Map<String, dynamic>> updateCarefree(int id, {String? name, double? monthlyAmount}) async {
    calls.add('updateCarefree');
    carefreeSent = {'id': id, 'monthlyAmount': monthlyAmount, 'name': name};
    return {};
  }

  final List<int> deletedCarefree = [];
  @override
  Future<void> deleteCarefree(int id) async {
    calls.add('deleteCarefree');
    deletedCarefree.add(id);
  }

  // v0.16.0: money set aside from an income stream
  final List<String?> streamMonthsAsked = [];
  @override
  Future<List<dynamic>> getCarefreeStreams({String? month}) async {
    streamMonthsAsked.add(month);
    // a test can give one answer per month ('getCarefreeStreams:2026-11'); every other month gets 'getCarefreeStreams'
    return (responses['getCarefreeStreams:$month'] as List<dynamic>?) ?? (responses['getCarefreeStreams'] as List<dynamic>?) ?? <dynamic>[];
  }
  @override
  Future<List<dynamic>> getCarefreeAdditions(int fundId) async => (responses['getCarefreeAdditions'] as List<dynamic>?) ?? <dynamic>[];
  Map<String, Object?>? addMoneySent;
  @override
  Future<Map<String, dynamic>> addCarefreeMoney(int fundId, {required String streamKind, required int streamId, double? amount, double? percent, String? note, String? month}) async {
    calls.add('addCarefreeMoney');
    addMoneySent = {'fundId': fundId, 'streamKind': streamKind, 'streamId': streamId, 'amount': amount, 'percent': percent, 'note': note, 'month': month};
    if (throwing.containsKey('addCarefreeMoney')) throw throwing['addCarefreeMoney']!;
    return {'id': 1};
  }

  final List<int> removedAdditions = [];
  @override
  Future<void> deleteCarefreeAddition(int fundId, int additionId) async {
    calls.add('deleteCarefreeAddition');
    removedAdditions.add(additionId);
  }

  @override
  Future<List<dynamic>> getCarefreeTransactions(int id, {int limit = 100}) async => (responses['getCarefreeTransactions'] as List<dynamic>?) ?? [];
  @override
  Future<Map<String, dynamic>> getTripBucket() async => _answer('getTripBucket');

  // ── Money Map, budgets, shared expenses (v0.12.0) ──
  /// Every getMoneyMap call, as {period, month, year}, so a test can check what the screen asked for.
  final List<Map<String, Object?>> moneyMapRequests = [];
  final List<Map<String, dynamic>> amountSaves = [];
  final List<Map<String, dynamic>> budgetCategoryUpdates = [];
  final List<Map<String, dynamic>> transactionUpdates = [];
  final List<Map<String, dynamic>> repaymentsCreated = [];
  final List<int> repaymentsDeleted = [];

  @override
  Future<Map<String, dynamic>> getMoneyMap({String period = 'month', String? month, int? year}) async {
    moneyMapRequests.add({'period': period, 'month': month, 'year': year});
    if (throwing.containsKey('getMoneyMap')) {
      calls.add('getMoneyMap');
      throw throwing['getMoneyMap']!;
    }
    if (failing.contains('getMoneyMap')) {
      calls.add('getMoneyMap');
      throw Exception('getMoneyMap failed');
    }
    final byPeriod = responses['getMoneyMap:$period'];
    if (byPeriod != null) return byPeriod as Map<String, dynamic>;
    return _answer('getMoneyMap');
  }

  @override
  Future<void> setBudgetAmounts(int budgetCategoryId, List<Map<String, dynamic>> entries) async {
    calls.add('setBudgetAmounts');
    if (failing.contains('setBudgetAmounts')) throw Exception('save failed');
    amountSaves.add({'id': budgetCategoryId, 'entries': entries});
  }

  @override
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
  }) async {
    calls.add('updateBudgetCategory');
    if (failing.contains('updateBudgetCategory')) throw Exception('update failed');
    budgetCategoryUpdates.add({'id': budgetCategoryId, 'categoryIds': categoryIds, 'expenseType': expenseType, 'clearExpenseType': clearExpenseType, 'effectiveMonth': effectiveMonth});
    return {'id': budgetCategoryId};
  }

  @override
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
      bool clearCarefree = false}) async {
    calls.add('updateTransaction');
    if (failing.contains('updateTransaction')) throw Exception('update failed');
    transactionUpdates.add({'id': id, 'isShared': isShared, 'othersShare': othersShare, 'clearOthersShare': clearOthersShare, 'shareWrittenOff': shareWrittenOff, 'kind': kind, 'carefreeFundId': carefreeFundId, 'clearCarefree': clearCarefree});
    return {'id': id, 'is_shared': isShared ?? false, 'others_share': othersShare};
  }

  @override
  Future<Map<String, dynamic>> getExpenseRepayments(int expenseId) async => _answer('getExpenseRepayments');

  // ── Spread (v0.14.0) ──
  final List<Map<String, dynamic>> spreadCalls = [];
  @override
  Future<Map<String, dynamic>> getSpread(int transactionId) async => _answer('getSpread');
  @override
  Future<Map<String, dynamic>> setSpread(int transactionId, {required String startMonth, required int months}) async {
    spreadCalls.add({'set': transactionId, 'start': startMonth, 'months': months});
    return _answer('setSpread', responses['getSpread'] as Map<String, dynamic>? ?? <String, dynamic>{});
  }

  @override
  Future<void> removeSpread(int transactionId) async {
    spreadCalls.add({'remove': transactionId});
    _answer('removeSpread', <String, dynamic>{});
  }

  @override
  Future<Map<String, dynamic>> getRefundSuggestions(int creditId) async => _answer('getRefundSuggestions', <String, dynamic>{'suggestions': []});
  @override
  Future<Map<String, dynamic>> matchSpreadRefund(int transactionId, {required int creditId, double? amount}) async {
    spreadCalls.add({'refund': transactionId, 'credit': creditId, 'amount': amount});
    return _answer('matchSpreadRefund', <String, dynamic>{});
  }

  @override
  Future<Map<String, dynamic>> getSpreadOverview() async => _answer('getSpreadOverview');

  // ── Invest tab (v0.14.0) ──
  final List<Map<String, dynamic>> investCalls = [];
  @override
  Future<Map<String, dynamic>> getSavings() async => _answer('getSavings');
  @override
  Future<void> setInvestTag({required int accountId, String? ticker, String? group, String? kind}) async {
    investCalls.add({'tag': accountId, 'ticker': ticker, 'group': group, 'kind': kind});
    _answer('setInvestTag', <String, dynamic>{});
  }

  @override
  Future<void> setInvestRule(String newHoldings) async {
    investCalls.add({'rule': newHoldings});
    _answer('setInvestRule', <String, dynamic>{});
  }

  @override
  Future<Map<String, dynamic>> getRetirement({String? period}) async {
    calls.add('getRetirement:${period ?? ''}');
    if (failing.contains('getRetirement')) throw Exception('getRetirement failed');
    return (responses['getRetirement:${period ?? ''}'] ?? responses['getRetirement']) as Map<String, dynamic>;
  }

  @override
  Future<void> setRetirementAnchor({required int accountId, required int year, double? startBalance, double? contributions, List<String> clear = const []}) async {
    investCalls.add({'anchor': accountId, 'year': year, 'start': startBalance, 'contributions': contributions, 'clear': clear});
    _answer('setRetirementAnchor', <String, dynamic>{});
  }

  @override
  Future<Map<String, dynamic>> getMoneyFlow() async => _answer('getMoneyFlow');
  @override
  Future<void> confirmBrokerageTransfer({required int outTxnId, required int invTxnId}) async {
    investCalls.add({'confirm': outTxnId, 'deposit': invTxnId});
    _answer('confirmBrokerageTransfer', <String, dynamic>{});
  }

  @override
  Future<void> confirmBankTransfer({required int outTxnId, required int inTxnId}) async {
    investCalls.add({'confirmBank': outTxnId, 'in': inTxnId});
    _answer('confirmBankTransfer', <String, dynamic>{});
  }

  @override
  Future<void> rejectTransfer({required int outTxnId, int? inTxnId, int? invTxnId}) async {
    investCalls.add({'reject': outTxnId, 'in': inTxnId, 'deposit': invTxnId});
    _answer('rejectTransfer', <String, dynamic>{});
  }

  @override
  Future<void> unlinkTransfer(int linkId) async {
    investCalls.add({'unlink': linkId});
    _answer('unlinkTransfer', <String, dynamic>{});
  }
  @override
  Future<Map<String, dynamic>> getCreditRepayments(int creditId) async => _answer('getCreditRepayments');
  @override
  Future<Map<String, dynamic>> getRepaymentSuggestions(int creditId) async => _answer('getRepaymentSuggestions');
  @override
  Future<List<dynamic>> getOpenCredits() async => _answer('getOpenCredits');
  @override
  Future<Map<String, dynamic>> createRepayment({required int expenseId, required int creditId, double? amount}) async {
    calls.add('createRepayment');
    if (failing.contains('createRepayment')) throw Exception('match failed');
    repaymentsCreated.add({'expenseId': expenseId, 'creditId': creditId, 'amount': amount});
    return responses['createRepayment'] as Map<String, dynamic>? ?? {'expense_id': expenseId, 'repaid': amount ?? 0, 'repayments': []};
  }

  @override
  Future<Map<String, dynamic>> deleteRepayment(int repaymentId) async {
    calls.add('deleteRepayment');
    repaymentsDeleted.add(repaymentId);
    return responses['deleteRepayment'] as Map<String, dynamic>? ?? {'repayments': [], 'repaid': 0};
  }

  // ── Bank connections, market ──
  @override
  Future<List<dynamic>> getPlaidItems() async => _answer('getPlaidItems');
  @override
  Future<Map<String, dynamic>> checkPlaidItem(int itemId) async => _answer('checkPlaidItem');
  @override
  Future<String> createPlaidRepairToken(int itemId) async => _answer('createPlaidRepairToken');
  @override
  Future<Map<String, dynamic>> plaidItemRepaired(int itemId) async => _answer('plaidItemRepaired');
  @override
  Future<List<dynamic>> getPlaidItemEvents(int itemId) async => _answer('getPlaidItemEvents');
  @override
  Future<Map<String, dynamic>> syncPlaidItem(int itemId) async => _answer('syncPlaidItem');
  @override
  Future<Map<String, dynamic>> getMarketIndices({String? start, String? end}) async => _answer('getMarketIndices');
  @override
  Future<Map<String, dynamic>> getPortfolioPerformance({String? start, String? end}) async => _answer('getPortfolioPerformance');

  // ── Buckets, accounts, income sources ──
  Map<String, dynamic>? lastCreate;
  Map<String, dynamic>? lastUpdate;
  Map<String, dynamic>? lastSourceCreate;
  final List<String> deleted = [];
  Map<String, dynamic>? lastPayment;

  @override
  Future<List<dynamic>> getAccounts() async => _answer('getAccounts');
  @override
  Future<List<dynamic>> getBuckets() async => _answer('getBuckets');
  @override
  Future<List<dynamic>> getIncomeSources() async => _answer('getIncomeSources', <dynamic>[]);
  @override
  Future<List<dynamic>> getCategories({String? kind}) async => _answer('getCategories:$kind', <dynamic>[]);
  @override
  Future<List<dynamic>> getBucketHistory(int bucketId, {int? limit}) async => _answer('getBucketHistory', <dynamic>[]);
  @override
  Future<Map<String, dynamic>> getRouting() async => _answer('getRouting');

  @override
  Future<Map<String, dynamic>> createBucket(Map<String, dynamic> data) async {
    calls.add('createBucket');
    if (failing.contains('createBucket')) throw Exception('create failed');
    lastCreate = data;
    return {'id': 99, ...data};
  }

  @override
  Future<Map<String, dynamic>> updateBucket(
    int bucketId,
    List<Map<String, dynamic>> allocations, {
    double? balance,
    double? maxLimit,
    bool includeMaxLimit = false,
    String? name,
    Map<String, dynamic>? goal,
    List<Map<String, dynamic>>? linkedAccounts,
  }) async {
    calls.add('updateBucket');
    if (failing.contains('updateBucket')) throw Exception('update failed');
    lastUpdate = {
      'id': bucketId,
      'allocations': allocations,
      'balance': balance,
      'maxLimit': maxLimit,
      'includeMaxLimit': includeMaxLimit,
      'name': name,
      'goal': goal,
      'linkedAccounts': linkedAccounts,
    };
    return {'id': bucketId};
  }

  @override
  Future<void> deleteBucket(int id) async {
    calls.add('deleteBucket');
    deleted.add('$id');
  }

  @override
  Future<void> recordBucketPayment(int bucketId, double amount, String? sourceAccountName) async {
    calls.add('recordBucketPayment');
    lastPayment = {'id': bucketId, 'amount': amount, 'account': sourceAccountName};
  }

  @override
  Future<Map<String, dynamic>> createIncomeSource(Map<String, dynamic> data) async {
    calls.add('createIncomeSource');
    if (throwing.containsKey('createIncomeSource')) throw throwing['createIncomeSource']!;
    if (failing.contains('createIncomeSource')) throw Exception('source failed');
    lastSourceCreate = data;
    return {'id': 500, 'account_name': 'Checking', ...data};
  }

  // ── Routing ──
  final List<Map<String, dynamic>> fixes = [];
  Map<String, dynamic>? lastSourceUpdate;
  Map<String, dynamic> fixResult = {
    'bucket': {'name': 'House'},
    'undo': [
      {'account_name': 'Checking', 'percentage': 10, 'income_source_id': 1},
    ],
  };

  @override
  Future<Map<String, dynamic>> applyRoutingFix(int bucketId, {int optionIndex = 0}) async {
    calls.add('applyRoutingFix');
    if (failing.contains('applyRoutingFix')) throw Exception('fix failed');
    fixes.add({'bucket_id': bucketId, 'option': optionIndex});
    return fixResult;
  }

  @override
  Future<Map<String, dynamic>> updateIncomeSource(int id, Map<String, dynamic> data) async {
    calls.add('updateIncomeSource');
    lastSourceUpdate = {'id': id, ...data};
    return {'id': id, ...data};
  }

  // ── Home planner ──
  final List<Map<String, dynamic>> createdScenarios = [];
  final List<int> deletedScenarios = [];

  @override
  Future<Map<String, dynamic>> getHomeRates() async => _answer('getHomeRates');
  @override
  Future<Map<String, dynamic>> getHomePrefill() async => _answer('getHomePrefill');
  @override
  Future<List<dynamic>> getHomeScenarios() async => _answer('getHomeScenarios', <dynamic>[]);
  @override
  Future<Map<String, dynamic>> createHomeScenario(String name, Map<String, dynamic> data) async {
    calls.add('createHomeScenario');
    if (failing.contains('createHomeScenario')) throw Exception('scenario failed');
    final saved = {'id': 100 + createdScenarios.length, 'name': name, 'data': data};
    createdScenarios.add(saved);
    return saved;
  }

  @override
  Future<void> deleteHomeScenario(int id) async {
    calls.add('deleteHomeScenario');
    deletedScenarios.add(id);
  }

  // ── Account syncing ──
  @override
  Future<Map<String, dynamic>> getMe() async => _answer('getMe');
  @override
  Future<Map<String, dynamic>> pauseAccountSync(int accountId) async => _answer('pauseAccountSync:$accountId');
  @override
  Future<Map<String, dynamic>> previewAccountResume(int accountId) async => _answer('previewAccountResume:$accountId');
  Map<int, String>? lastResumeDecisions;
  @override
  Future<Map<String, dynamic>> resumeAccountSync(int accountId, {Map<int, String> decisions = const {}}) async {
    lastResumeDecisions = decisions;
    return _answer('resumeAccountSync:$accountId');
  }

  // ── Readable names ──
  @override
  Future<Map<String, dynamic>> previewTidyNames() async => _answer('previewTidyNames');
  @override
  Future<int> tidyNames() async => _answer('tidyNames');

  // ── Deposits ──
  final List<Map<String, dynamic>> deposits = [];

  @override
  Future<void> recordAccountDeposit(int accountId, double amount, {int? incomeSourceId}) async {
    calls.add('recordAccountDeposit');
    if (failing.contains('recordAccountDeposit')) throw Exception('deposit failed');
    deposits.add({'account_id': accountId, 'amount': amount, 'income_source_id': incomeSourceId});
  }
}
