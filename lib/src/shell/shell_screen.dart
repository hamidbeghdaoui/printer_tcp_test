import 'package:flutter/material.dart';

import '../geidea/geidea_screen.dart';
import '../geidea/geidea_screen_controller.dart';
import '../nami/nami_screen.dart';
import '../nami/nami_screen_controller.dart';
import '../scanner/scanner_screen.dart';
import '../scanner/scanner_screen_controller.dart';
import '../vfd/vfd_screen.dart';
import '../vfd/vfd_screen_controller.dart';

/// Holds the simulators for the whole app run. Screens sit in an
/// IndexedStack so switching tabs keeps every server running.
class ShellScreen extends StatefulWidget {
  const ShellScreen({super.key, required this.printerPage});

  final Widget printerPage;

  @override
  State<ShellScreen> createState() => _ShellScreenState();
}

class _ShellScreenState extends State<ShellScreen> {
  final nami = NamiScreenController();
  final geidea = GeideaScreenController();
  final vfd = VfdScreenController();
  final scanner = ScannerScreenController();
  int index = 0;

  @override
  void dispose() {
    nami.dispose();
    geidea.dispose();
    vfd.dispose();
    scanner.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Row(
        children: [
          NavigationRail(
            selectedIndex: index,
            onDestinationSelected: (i) => setState(() => index = i),
            labelType: NavigationRailLabelType.all,
            destinations: const [
              NavigationRailDestination(
                icon: Icon(Icons.print_outlined),
                selectedIcon: Icon(Icons.print),
                label: Text('الطابعة'),
              ),
              NavigationRailDestination(
                icon: Icon(Icons.point_of_sale_outlined),
                selectedIcon: Icon(Icons.point_of_sale),
                label: Text('نامي'),
              ),
              NavigationRailDestination(
                icon: Icon(Icons.contactless_outlined),
                selectedIcon: Icon(Icons.contactless),
                label: Text('جيديا'),
              ),
              NavigationRailDestination(
                icon: Icon(Icons.tv_outlined),
                selectedIcon: Icon(Icons.tv),
                label: Text('VFD'),
              ),
              NavigationRailDestination(
                icon: Icon(Icons.qr_code_scanner_outlined),
                selectedIcon: Icon(Icons.qr_code_scanner),
                label: Text('الماسح'),
              ),
            ],
          ),
          const VerticalDivider(width: 1),
          Expanded(
            child: IndexedStack(
              index: index,
              children: [
                widget.printerPage,
                NamiScreen(con: nami),
                GeideaScreen(con: geidea),
                VfdScreen(con: vfd),
                ScannerScreen(con: scanner),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
