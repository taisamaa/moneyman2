/// A Money Map response in the server's shape, for the widget tests. March 2026: pay 5000, rent 1650 (fixed), groceries 440 and eating out 130
/// (flexible, eating out over its own 100), 140 of health spending in no budget. Overall budget 2450 against 2360 spent, so the overall holds
/// and Eating out is *covered*.
Map<String, dynamic> moneyMapResponse({
  String period = 'month',
  bool overallOver = false,
  bool covered = true,
  double overBy = 0,
  List<int> years = const [2025, 2026],
  int? year,
  bool empty = false,
  bool noUnbudgeted = false,
}) {
  if (empty) {
    return {
      'period': period, 'label': 'March 2026', 'sub': 'Complete month', 'complete': true, 'month': '2026-03', 'months': ['2026-01', '2026-02', '2026-03'], 'year': year, 'years': years,
      'budget_year_start_month': 1,
      'money_in': {'total': 0, 'income': 0, 'credits': 0, 'funded_from_savings': 0},
      'layers': [],
      'spent': 0,
      'over_by': 0,
      'strip': {'net_saved': 0, 'next_month_start': 0, 'hysa_from': 0, 'hysa_to': 0},
      'bars': {
        'groups': [
          {'id': 'fixed', 'name': 'Fixed bills', 'budget': 0, 'actual': 0, 'categories': []},
          {'id': 'flex', 'name': 'Flexible spending', 'budget': 0, 'actual': 0, 'categories': []},
          {'id': 'unb', 'name': 'Unbudgeted', 'budget': 0, 'actual': 0, 'categories': []},
        ],
        'overall': {'budget': 0, 'spent': 0, 'diff': 0, 'over': false, 'unbudgeted': 0, 'over_categories': 0, 'over_sum': 0, 'unused': 0, 'basis': 'to_date'},
      },
    };
  }
  final labels = {
    'month': ('March 2026', 'Complete month'),
    'ytd': ('Jan 2026 to Nov 2026', 'Budget year start to today'),
    'year': ('Jan 2026 to Nov 2026', 'Full-year budget, 11 of 12 months spent'),
  };
  return {
    'period': period,
    'label': labels[period]!.$1,
    'sub': labels[period]!.$2,
    'complete': period == 'month',
    'month': '2026-03',
    'months': ['2026-01', '2026-02', '2026-03'],
    'year': period == 'month' ? null : (year ?? 2026),
    'years': years,
    'budget_year_start_month': 1,
    'money_in': {'total': 5000, 'income': 5000, 'credits': 0, 'funded_from_savings': 0},
    'layers': [
      {'id': 'cat:1', 'name': 'Housing', 'hint': 'Fixed bill · budget \$1,650.00', 'group': 'fixed', 'amount': 1650, 'pct': 33},
      {'id': 'cat:2', 'name': 'Food', 'hint': 'Flexible · budget \$600.00', 'group': 'flex', 'amount': 440, 'pct': 8.8},
      {'id': 'cat:3', 'name': 'Eating out', 'hint': 'Flexible · budget \$100.00', 'group': 'flex', 'amount': 130, 'pct': 2.6},
      {'id': 'unb', 'name': 'Unbudgeted', 'hint': 'Spending in no budget category', 'group': 'unb', 'amount': noUnbudgeted ? 0 : 140, 'pct': 2.8},
      {'id': 'left', 'name': 'Left over', 'hint': 'Came in but not spent', 'group': null, 'amount': 2640, 'pct': 52.8},
    ],
    'spent': 2360,
    'over_by': overBy,
    'strip': {'net_saved': 2640, 'next_month_start': 2640, 'hysa_from': 0, 'hysa_to': 300},
    'bars': {
      'groups': [
        {'id': 'fixed', 'name': 'Fixed bills', 'budget': 1650, 'actual': 1650, 'categories': [
          {'id': 1, 'name': 'Housing', 'icon': null, 'color': null, 'budget': 1650, 'actual': 1650, 'over': false, 'covered': false},
        ]},
        {'id': 'flex', 'name': 'Flexible spending', 'budget': 700, 'actual': 570, 'categories': [
          {'id': 3, 'name': 'Eating out', 'icon': null, 'color': null, 'budget': 100, 'actual': 130, 'over': true, 'covered': !overallOver && covered},
          {'id': 2, 'name': 'Food', 'icon': null, 'color': null, 'budget': 600, 'actual': 440, 'over': false, 'covered': false},
        ]},
        {'id': 'unb', 'name': 'Unbudgeted', 'budget': 0, 'actual': noUnbudgeted ? 0 : 140, 'categories': noUnbudgeted ? [] : [
          {'id': 9, 'name': 'Health', 'icon': null, 'color': null, 'budget': null, 'actual': 140, 'over': false, 'covered': false},
        ]},
      ],
      'overall': {
        'budget': overallOver ? 2350 : 2450, 'spent': 2360, 'diff': overallOver ? -10 : 90, 'over': overallOver, 'unbudgeted': noUnbudgeted ? 0 : 140,
        'over_categories': 1, 'over_sum': 30, 'unused': 160, 'basis': period == 'year' ? 'annual' : 'to_date',
      },
    },
  };
}

/// getBudgets, in the server's shape.
Map<String, dynamic> budgetsResponse({bool none = false, bool withUnassigned = true}) => {
      'month': '2026-11',
      'total_spent': 0,
      'total_budgeted': 2450,
      'budget_categories': none
          ? []
          : [
              {'id': 1, 'name': 'Housing', 'icon': null, 'color': null, 'expense_type': 'fixed', 'monthly_limit': 1650, 'spent': 0,
               'member_categories': [{'category_id': 11, 'name': 'Rent', 'spent': 0}]},
              {'id': 2, 'name': 'Food', 'icon': null, 'color': null, 'expense_type': 'variable', 'monthly_limit': 700, 'spent': 0,
               'member_categories': [{'category_id': 12, 'name': 'Groceries', 'spent': 0}, {'category_id': 13, 'name': 'Eating Out', 'spent': 0}]},
              {'id': 3, 'name': 'Fun', 'icon': null, 'color': null, 'expense_type': null, 'monthly_limit': null, 'spent': 0, 'member_categories': []},
            ],
      'unassigned_categories': withUnassigned
          ? [
              {'category_id': 20, 'name': 'Health', 'icon': null, 'color': null, 'spent': 140},
              {'category_id': 21, 'name': 'Gifts', 'icon': null, 'color': null, 'spent': 0},
            ]
          : [],
    };
