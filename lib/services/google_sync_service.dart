import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:googleapis/drive/v3.dart' as drive;
import 'package:googleapis/sheets/v4.dart' as sheets;
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import '../models/lamp_record.dart';
import 'id_utils.dart';
import 'awex_model_catalog.dart';
import 'local_db.dart';
import 'photo_service.dart';

enum SyncStopReason {
  none,
  networkCircuitOpen,
  hardItemError,
}

class SyncCycleResult {
  final int pushedCount;
  final int pulledCount;
  final int pendingQueueCount;
  final SyncStopReason stopReason;
  final String? message;

  const SyncCycleResult({
    required this.pushedCount,
    required this.pulledCount,
    required this.pendingQueueCount,
    this.stopReason = SyncStopReason.none,
    this.message,
  });
}

class DriveItemInfo {
  final String id;
  final String name;
  final bool isShared;

  DriveItemInfo({
    required this.id,
    required this.name,
    this.isShared = false,
  });
}
