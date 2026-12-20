import 'package:dream_logs/features/shell/dream_shell.dart';
import 'package:dream_logs/models/character_photo.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('Five tabs, and My Dreams stays on one line at narrow width',
      (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var selected = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        bottomNavigationBar: DreamBottomNav(
          selectedIndex: 0,
          onSelected: (i) => selected = i,
        ),
      ),
    ));
    expect(find.text('Discover'), findsNothing);
    expect(find.text('Home'), findsOneWidget);
    final label = tester.widget<Text>(find.text('My Dreams'));
    expect(label.maxLines, 1);
    expect(label.softWrap, false);
    await tester.tap(find.text('My Dreams'));
    expect(selected, 3);
    expect(tester.takeException(), isNull);
  });

  test('All defaults are selected until an explicit override replaces them', () {
    const photos = [
      CharacterPhoto(id: 'one', storagePath: 'one', availableForFriends: false, isDefault: true),
      CharacterPhoto(id: 'two', storagePath: 'two', availableForFriends: true, isDefault: true),
      CharacterPhoto(id: 'three', storagePath: 'three', availableForFriends: true, isDefault: false),
    ];
    expect(CharacterPhoto.resolve(photos, null), ['one', 'two']);
    expect(CharacterPhoto.resolve(photos, ['three']), ['three']);
    final approved = photos.where((p) => p.availableForFriends).toList();
    expect(CharacterPhoto.resolve(approved, null), ['two']);
    expect(CharacterPhoto.resolve(approved, ['one']), isEmpty);
  });
}
