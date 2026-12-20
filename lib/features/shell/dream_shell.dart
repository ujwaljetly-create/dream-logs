import 'package:flutter/material.dart';
import '../../core/theme/app_theme.dart';
import '../home/home_screen.dart';
import '../create/create_dream_screen.dart';
import '../cast/dream_cast_screen.dart';
import '../profile/profile_screen.dart';
import '../dreams/dream_library_screen.dart';

class DreamShell extends StatefulWidget {
  const DreamShell({super.key});
  @override
  State<DreamShell> createState() => _DreamShellState();
}

class _DreamShellState extends State<DreamShell> {
  int index = 0;
  final pages = const [
    HomeScreen(),
    CreateDreamScreen(),
    DreamCastScreen(),
    DreamLibraryScreen(),
    ProfileScreen(),
  ];

  @override
  Widget build(BuildContext context) => Scaffold(
    body: IndexedStack(index: index, children: pages),
    bottomNavigationBar: DreamBottomNav(
      selectedIndex: index,
      onSelected: (value) => setState(() => index = value),
    ),
  );
}

class DreamBottomNav extends StatelessWidget {
  const DreamBottomNav({super.key, required this.selectedIndex, required this.onSelected});
  final int selectedIndex;
  final ValueChanged<int> onSelected;

  static const destinations = [
    (Icons.home_outlined, Icons.home, 'Home'),
    (Icons.auto_awesome, Icons.auto_awesome, 'Dream'),
    (Icons.people_outline, Icons.people, 'Cast'),
    (Icons.collections_bookmark_outlined, Icons.collections_bookmark, 'My Dreams'),
    (Icons.person_outline, Icons.person, 'Profile'),
  ];

  @override
  Widget build(BuildContext context) => Material(
    color: DreamColors.surface,
    child: SafeArea(top: false, child: SizedBox(
      height: 72,
      child: Row(children: [
        for (var i = 0; i < destinations.length; i++)
          Expanded(child: Semantics(
            button: true, selected: selectedIndex == i,
            label: destinations[i].$3, onTap: () => onSelected(i),
            child: InkWell(
              onTap: () => onSelected(i),
              child: ExcludeSemantics(child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 8),
                child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                  Container(
                    width: 52, height: 32,
                    decoration: BoxDecoration(
                      color: selectedIndex == i ? DreamColors.violet.withValues(alpha: .25) : Colors.transparent,
                      borderRadius: BorderRadius.circular(18),
                    ),
                    child: Icon(selectedIndex == i ? destinations[i].$2 : destinations[i].$1,
                      color: selectedIndex == i ? DreamColors.text : DreamColors.muted),
                  ),
                  const SizedBox(height: 4),
                  SizedBox(height: 18, child: FittedBox(fit: BoxFit.scaleDown,
                    child: Text(destinations[i].$3, maxLines: 1, softWrap: false,
                      style: TextStyle(fontSize: 11, fontFamily: 'Arial',
                        color: selectedIndex == i ? DreamColors.text : DreamColors.muted)))),
                ]),
              )),
            ),
          )),
      ]),
    )),
  );
}
