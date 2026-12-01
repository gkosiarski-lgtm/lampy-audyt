import 'package:flutter/material.dart';
import 'screens/map_home_screen.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const LampyAudytApp());
}

class LampyAudytApp extends StatelessWidget {
  const LampyAudytApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Audyt Opraw Awaryjnych',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFFA61499)),
        useMaterial3: true,
      ),
      home: const MapHomeScreen(),
    );
  }
}
