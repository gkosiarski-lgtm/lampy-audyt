import 'package:flutter/material.dart';
import 'screens/map_home_screen.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  ErrorWidget.builder = (FlutterErrorDetails details) {
    return Material(
      color: const Color(0xFF1E1E1E),
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: SingleChildScrollView(
            child: Text(
              'Błąd UI:\n${details.exceptionAsString()}',
              style: const TextStyle(color: Colors.amber, fontSize: 12),
            ),
          ),
        ),
      ),
    );
  };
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
