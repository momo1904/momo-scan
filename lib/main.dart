import 'package:material_ui/material_ui.dart';

import 'home_screen.dart';

void main() {
  runApp(const MomoScanApp());
}

class MomoScanApp extends StatelessWidget {
  const MomoScanApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'MomoScan',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.teal),
        useMaterial3: true,
      ),
      home: const HomeScreen(),
    );
  }
}
