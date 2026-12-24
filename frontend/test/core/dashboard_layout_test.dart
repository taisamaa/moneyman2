import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/core/dashboard_layout.dart';

OverviewLayout _layout(List<(String, WidgetSize, bool)> items) =>
    OverviewLayout([for (final (id, size, hidden) in items) Placement(id, size, hidden)]);

List<String> _ids(List<Placement> p) => p.map((w) => w.id).toList();

void main() {
  group('registry', () {
    test('every widget has a title, a description and at least one size', () {
      for (final s in kWidgetSpecs) {
        expect(s.title, isNotEmpty);
        expect(s.description, isNotEmpty);
        expect(s.sizes, isNotEmpty);
      }
    });

    test('ids are unique', () {
      final ids = kWidgetSpecs.map((s) => s.id).toList();
      expect(ids.toSet().length, ids.length);
    });

    test('only widgets with two sizes can be resized', () {
      expect(specFor('nw')!.canResize, isFalse);
      expect(specFor('runway')!.canResize, isTrue);
      expect(specFor('nope'), isNull);
    });

    test('the widget ids match the ones the server accepts', () {
      // mirrors services/dashboard_service.py WIDGETS
      expect(kWidgetSpecs.map((s) => s.id).toSet(),
          {'nw', 'runway', 'savings', 'goals', 'cashflow', 'budget', 'upcoming', 'spending', 'recent', 'invest', 'trips', 'attention'});
    });
  });

  group('JSON', () {
    test('reads the server response, dropping widgets this build does not know', () {
      final l = OverviewLayout.fromJson({
        'is_default': true,
        'widgets': [
          {'id': 'nw', 'size': 'full', 'hidden': false},
          {'id': 'future-widget', 'size': 'full', 'hidden': false},
          {'id': 'runway', 'size': 'half', 'hidden': true},
        ]
      });
      expect(l.isDefault, isTrue);
      expect(_ids(l.widgets), ['nw', 'runway']);
      expect(l.hiddenWidgets.single.id, 'runway');
    });

    test('an unsupported size falls back to one the widget supports', () {
      final l = OverviewLayout.fromJson({
        'widgets': [
          {'id': 'nw', 'size': 'half'},
          {'id': 'runway', 'size': 'giant'},
        ]
      });
      expect(l.widgets[0].size, WidgetSize.full);
      expect(specFor('runway')!.sizes, contains(l.widgets[1].size));
    });

    test('writes what the server expects back', () {
      final l = _layout([('nw', WidgetSize.full, false), ('runway', WidgetSize.half, true)]);
      expect(l.toJson(), {
        'widgets': [
          {'id': 'nw', 'size': 'full', 'hidden': false},
          {'id': 'runway', 'size': 'half', 'hidden': true},
        ]
      });
    });
  });

  group('editing', () {
    final base = _layout([
      ('a', WidgetSize.full, false),
      ('b', WidgetSize.full, true), // hidden, sits between visible widgets
      ('c', WidgetSize.full, false),
      ('d', WidgetSize.full, false),
    ]);

    // Editing works on ids the registry does not know too, so use real ones.
    final real = _layout([
      ('nw', WidgetSize.full, false),
      ('invest', WidgetSize.full, true),
      ('goals', WidgetSize.full, false),
      ('budget', WidgetSize.full, false),
    ]);

    test('moving a visible widget changes the visible order and keeps hidden ones put', () {
      final moved = real.moveVisible(2, 0); // budget to the front
      expect(_ids(moved.visible), ['budget', 'nw', 'goals']);
      expect(_ids(moved.hiddenWidgets), ['invest']);
    });

    test('moving down works with the list-slot numbering of a reorderable list', () {
      final moved = real.moveVisible(0, 2); // nw to the last visible slot
      expect(_ids(moved.visible), ['goals', 'budget', 'nw']);
    });

    test('moving to the same place, or out of range, changes nothing', () {
      expect(_ids(real.moveVisible(1, 1).widgets), _ids(real.widgets));
      expect(_ids(real.moveVisible(9, 0).widgets), _ids(real.widgets));
    });

    test('moves are not lost: every widget is still present once', () {
      final moved = real.moveVisible(0, 2).moveVisible(1, 0);
      expect(_ids(moved.widgets)..sort(), _ids(real.widgets)..sort());
    });

    test('hiding takes a widget out of the visible list', () {
      final h = real.hide('goals');
      expect(_ids(h.visible), ['nw', 'budget']);
      expect(_ids(h.hiddenWidgets), ['invest', 'goals']);
    });

    test('showing puts it after the last visible widget', () {
      final s = real.show('invest');
      expect(_ids(s.visible), ['nw', 'goals', 'budget', 'invest']);
      expect(s.hiddenWidgets, isEmpty);
    });

    test('resizing only works for widgets that support two sizes', () {
      final l = _layout([('runway', WidgetSize.half, false), ('nw', WidgetSize.full, false)]);
      expect(l.toggleSize('runway').widgets[0].size, WidgetSize.full);
      expect(l.toggleSize('runway').toggleSize('runway').widgets[0].size, WidgetSize.half);
      expect(l.toggleSize('nw').widgets[1].size, WidgetSize.full);
    });

    test('an edited layout is no longer marked as the default', () {
      final l = OverviewLayout(real.widgets, isDefault: true);
      expect(l.hide('goals').isDefault, isFalse);
      expect(l.moveVisible(0, 1).isDefault, isFalse);
    });

    test('unknown ids are ignored by show', () {
      expect(_ids(real.show('zzz').widgets), _ids(real.widgets));
      expect(base.visible.length, 3);
    });
  });
}
