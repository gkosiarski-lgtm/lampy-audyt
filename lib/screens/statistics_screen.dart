import 'package:flutter/material.dart';
import '../models/lamp_record.dart';
import '../services/awex_model_catalog.dart';
import '../services/local_db.dart';

class StatMapFilterResult {
  final String title;
  final Set<String> normIds;
  const StatMapFilterResult({required this.title, required this.normIds});
}

class StatisticsScreen extends StatefulWidget {
  const StatisticsScreen({super.key});

  static const Map<String, String> legendDescriptions = {
    'Q1': 'Oprawa typu AXPO/6W/B/2/SE/RU/WH IP65 firmy AWEX',
    'Q2': 'Oprawa typu AXPC/6W/B/2/SE/RU/WH IP65 firmy AWEX',
    'Q5': 'Oprawa typu AXNO/6W/B/2/SE/RU/WH IP65 firmy AWEX',
    'Q6': 'Oprawa typu AXNC/6W/B/2/SE/RU/WH IP65 firmy AWEX',
    'R1': 'Oprawa typu AXNA/6W/B/2/SE/RU/WH IP65 firmy AWEX',
    'H1': 'Oprawa typu HWM/3,2W/B/2/SE/RU/TR IP65 firmy AWEX',
    'H3': 'Oprawa typu HWD/3x1W/B/2/SE/RU/TR IP65 z soczewkami do wysokości 12m firmy AWEX',
    'P2': 'Oprawa typu TL/3,2W/B/2/SE/RU/TR IP65 firmy AWEX',
    'P4': 'Oprawa typu ODB/3x1W/B/2/SE/RU/WH IP65 + termostat HTR20 i grzałka firmy AWEX',
    'Y2': 'Oprawa typu IFAS/1,2W/B/2/SA/RU/GR IP44 + piktogram firmy AWEX',
    'Y3': 'Oprawa typu HL/1,2W/B/2/SA/RU/OP IP65 + piktogram firmy AWEX',
    'Y4': 'Oprawa typu HLD/1,2W/B/2/SA/RU/OP IP65 + piktogram firmy AWEX',
  };

  static const List<String> legendOrder = ['Q1', 'Q2', 'Q5', 'Q6', 'R1', 'H1', 'H3', 'P2', 'P4', 'Y2', 'Y3', 'Y4'];

  static String normalizeLegendBaseCode(String rawLampModel) {
    final parsed = AwexModelCatalog.parseModelEntry(rawLampModel);
    final rawCode = parsed.code.isNotEmpty
        ? parsed.code
        : (AwexModelCatalog.extractPlanModelCode(rawLampModel) ?? '');
    final up = rawCode.trim().toUpperCase().replaceAll(' ', '');
    if (up.isEmpty) return '';
    if (up.startsWith('Q1')) return 'Q1';
    if (up.startsWith('Q2')) return 'Q2';
    if (up.startsWith('Q5')) return 'Q5';
    if (up.startsWith('Q6')) return 'Q6';
    if (up.startsWith('R1')) return 'R1';
    if (up.startsWith('H1')) return 'H1';
    if (up.startsWith('H3')) return 'H3';
    if (up.startsWith('P2')) return 'P2';
    if (up.startsWith('P4')) return 'P4';
    if (up.startsWith('Y2')) return 'Y2';
    if (up.startsWith('Y3')) return 'Y3';
    if (up.startsWith('Y4')) return 'Y4';
    return up;
  }


  static ({
    Set<String> allMismatchIds,
    Map<String, Set<String>> mismatchIdsByModel,
    Map<String, List<String>> matchingModelsByCap,
    Map<String, String> dominantCapByModel,
  }) analyzeModelBatteryConsistency(Iterable<LampStatus> statuses) {
    final active = statuses.where((s) => !s.isDeleted).toList();
    // 1. Zliczamy czestosc par (model -> pojemnosc) wsrod wykonanych opraw bez adnotacji wyjatku
    final Map<String, Map<String, int>> capCountsByModel = {};
    final Map<String, Map<String, int>> modelCountsByCap = {};

    for (final s in active) {
      if (!s.hasBattery) continue;
      if (s.comment.toLowerCase().contains('wyjątek rodzaju baterii')) continue;
      final baseCode = normalizeLegendBaseCode(s.lampModel);
      final cap = AwexModelCatalog.normalizeBatteryToMah(s.batteryCapacity);
      if (baseCode.isEmpty || cap.isEmpty) continue;
      capCountsByModel.putIfAbsent(baseCode, () => <String, int>{})[cap] =
          (capCountsByModel[baseCode]?[cap] ?? 0) + 1;
      modelCountsByCap.putIfAbsent(cap, () => <String, int>{})[baseCode] =
          (modelCountsByCap[cap]?[baseCode] ?? 0) + 1;
    }

    // Dominujaca pojemnosc dla kazdego modelu (jesli probka >= 2 szt.)
    final Map<String, String> dominantCapForModel = {};
    capCountsByModel.forEach((mod, counts) {
      final sorted = counts.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
      if (sorted.isNotEmpty && sorted.first.value >= 2) {
        dominantCapForModel[mod] = sorted.first.key;
      }
    });

    final Map<String, List<String>> matchingModelsByCap = {};
    modelCountsByCap.forEach((cap, counts) {
      final sorted = counts.entries.where((e) => e.value >= 2).toList()
        ..sort((a, b) => b.value.compareTo(a.value));
      if (sorted.isNotEmpty) {
        matchingModelsByCap[cap] = sorted.map((e) => e.key).toList();
      }
    });

    final Set<String> allMismatchIds = {};
    final Map<String, Set<String>> mismatchIdsByModel = {};

    for (final s in active) {
      if (!s.hasBattery) continue;
      if (s.comment.toLowerCase().contains('wyjątek rodzaju baterii')) continue;
      final baseCode = normalizeLegendBaseCode(s.lampModel);
      final cap = AwexModelCatalog.normalizeBatteryToMah(s.batteryCapacity);
      if (baseCode.isEmpty || cap.isEmpty) continue;
      final expectedCap = dominantCapForModel[baseCode];
      if (expectedCap != null && expectedCap != cap) {
        final normId = _normStatId(
          s.actualId.trim().isNotEmpty && s.actualId.trim().toLowerCase() != 'brak'
              ? s.actualId
              : s.baseId,
        );
        if (normId.isNotEmpty) {
          allMismatchIds.add(normId);
          mismatchIdsByModel.putIfAbsent(baseCode, () => <String>{}).add(normId);
        }
      }
    }

    return (
      allMismatchIds: allMismatchIds,
      mismatchIdsByModel: mismatchIdsByModel,
      matchingModelsByCap: matchingModelsByCap,
      dominantCapByModel: dominantCapForModel,
    );
  }


  static ({String capMah, String tech}) extractBatteryHintFromComment(String rawComment) {
    final c = rawComment.toLowerCase().trim();
    if (c.isEmpty) return (capMah: '', tech: '');

    String tech = '';
    if (c.contains('lifepo') || c.contains('life po4') || c.contains('lifep04')) {
      tech = 'LiFePO4';
    } else if (c.contains('li-ion') || c.contains('liion') || c.contains('litow')) {
      tech = 'Li-Ion';
    } else if (c.contains('nicd') || c.contains('ni-cd') || c.contains('kadm')) {
      tech = 'NiCd';
    } else if (c.contains('nimh') || c.contains('ni-mh')) {
      tech = 'NiMH';
    }

    if (c.contains('twix')) {
      return (capMah: '8000p mAh', tech: tech.isNotEmpty ? tech : 'NiMH');
    }

    final capMatch = RegExp(r'(8000p?|6000|3000|2500|1600|1500)\s*(?:mah)?').firstMatch(c);
    if (capMatch != null) {
      final rawCap = capMatch.group(1)!;
      final normCap = AwexModelCatalog.normalizeBatteryToMah(rawCap);
      return (capMah: normCap, tech: tech.isNotEmpty ? tech : 'NiMH');
    }

    if (RegExp(r'\b6k\b').hasMatch(c)) {
      return (capMah: '6000 mAh', tech: tech.isNotEmpty ? tech : 'LiFePO4');
    }

    return (capMah: '', tech: tech);
  }

  static String extractBatteryTech(LampStatus s) {
    final direct = s.batteryTech.trim();
    if (direct.isNotEmpty) {
      final up = direct.toUpperCase().replaceAll(' ', '');
      if (up.contains('LIFE')) return 'LiFePO4';
      if (up.contains('LI-ION') || up.contains('LIION') || up.contains('LIT')) return 'Li-Ion';
      if (up.contains('NICD') || up.contains('NI-CD')) return 'NiCd';
      if (up.contains('NIMH') || up.contains('NI-MH')) return 'NiMH';
      return direct;
    }
    final c = s.comment.toLowerCase();
    if (c.contains('lifepo') || c.contains('life')) return 'LiFePO4';
    if (c.contains('li-ion') || c.contains('liion') || c.contains('litow')) return 'Li-Ion';
    if (c.contains('nicd') || c.contains('ni-cd') || c.contains('kadm')) return 'NiCd';
    if (c.contains('nimh') || c.contains('ni-mh')) return 'NiMH';
    return 'NiMH';
  }

  static bool isTodayDateString(String rawDate, DateTime now) {
    final s = rawDate.trim();
    if (s.isEmpty) return false;
    final y = now.year.toString();
    final m = now.month.toString().padLeft(2, '0');
    final d = now.day.toString().padLeft(2, '0');
    if (s.startsWith('$y-$m-$d')) return true;
    if (s.startsWith('$d.$m.$y') || s.startsWith('$d-$m-$y') || s.startsWith('$d/$m/$y')) return true;
    return false;
  }
  static Future<StatMapFilterResult?> showDailySummaryDialog(BuildContext context) async {
    final now = DateTime.now();
    final statusesMap = await LocalDb.instance.getAllStatusesMap();
    final active = statusesMap.values.where((s) => !s.isDeleted).toList();
    int todayAllOps = 0, todayBatteries = 0, todayModules = 0;
    final Map<String, Set<String>> todayIdsByType = {};
    final Set<String> allTodayBatIds = {};

    for (final s in active) {
      if (!isTodayDateString(s.updatedAt, now)) continue;
      todayAllOps++;
      if (s.hasModule) todayModules++;
      if (s.hasBattery) {
        todayBatteries++;
        final normId = _normStatId(s.actualId.trim().isNotEmpty && s.actualId.trim().toLowerCase() != 'brak' ? s.actualId : s.baseId);
        if (normId.isNotEmpty) allTodayBatIds.add(normId);
        final parsed = AwexModelCatalog.parseModelEntry(s.lampModel);
        final cap = AwexModelCatalog.normalizeBatteryToMah(s.batteryCapacity.trim().isNotEmpty ? s.batteryCapacity : parsed.batteryCapacity);
        final tech = extractBatteryTech(s);
        final label = '${cap.isNotEmpty ? cap : "Nieokreślona"} ($tech)';
        if (normId.isNotEmpty) todayIdsByType.putIfAbsent(label, () => <String>{}).add(normId);
      }
    }
    final sortedTypes = todayIdsByType.entries.toList()..sort((a, b) => b.value.length.compareTo(a.value.length));
    if (!context.mounted) return null;

    return await showDialog<StatMapFilterResult>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Row(children: [
          Icon(Icons.today, color: Colors.indigo.shade700),
          const SizedBox(width: 8),
          Expanded(child: Text('Bilans dnia (${now.day.toString().padLeft(2, '0')}.${now.month.toString().padLeft(2, '0')}.${now.year})', style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold))),
        ]),
        content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          InkWell(
            onTap: allTodayBatIds.isEmpty ? null : () => Navigator.of(ctx).pop(StatMapFilterResult(title: 'Dzisiejsze wymiany baterii (${allTodayBatIds.length})', normIds: allTodayBatIds)),
            child: Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(color: Colors.green.shade50, borderRadius: BorderRadius.circular(8), border: Border.all(color: Colors.green.shade300)),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Wymienione baterie dzisiaj: $todayBatteries szt.', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15, color: Colors.green.shade900)),
                const SizedBox(height: 4),
                Text('Wszystkie obsłużone oprawy dzisiaj: $todayAllOps szt.', style: const TextStyle(fontSize: 13)),
                if (todayModules > 0) Text('Wymienione moduły dzisiaj: $todayModules szt.', style: const TextStyle(fontSize: 13)),
              ]),
            ),
          ),
          const SizedBox(height: 12),
          const Text('Zużyte baterie dzisiaj (dotknij, aby pokazać na planie):', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
          const SizedBox(height: 6),
          if (sortedTypes.isEmpty)
            Text('Brak zapisanych wymian baterii z dzisiejszą datą.', style: TextStyle(fontSize: 12, color: Colors.grey.shade700))
          else
            ...sortedTypes.map((e) => InkWell(
                  onTap: () => Navigator.of(ctx).pop(StatMapFilterResult(title: 'Dzisiaj: ${e.key}', normIds: e.value)),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 5),
                    child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                      Expanded(child: Text('• ${e.key}', style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, decoration: TextDecoration.underline))),
                      Text('${e.value.length} szt.', style: const TextStyle(fontSize: 13, fontWeight: FontWeight.bold)),
                    ]),
                  ),
                )),
        ])),
        actions: [
          TextButton(
            onPressed: () async {
              Navigator.of(ctx).pop();
              final res = await Navigator.of(context).push<StatMapFilterResult>(MaterialPageRoute(builder: (_) => const StatisticsScreen()));
              if (res != null && context.mounted) {
                // Wynik przekazany wyzej
              }
            },
            child: const Text('Pełna statystyka'),
          ),
          FilledButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Zamknij')),
        ],
      ),
    );
  }

  @override
  State<StatisticsScreen> createState() => _StatisticsScreenState();
}

class _StatBucket {
  final String key, title, subtitle, symbol;
  final bool isSpecialTech;
  final Set<String> doneIds = {};
  final Set<String> remainingIds = {};
  final Map<String, ({int done, int remaining})> batteryBreakdown = {};
  _StatBucket({required this.key, required this.title, this.subtitle = '', this.symbol = '', this.isSpecialTech = false});
  int get done => doneIds.length;
  int get remaining => remainingIds.length;
  int get total => done + remaining;
}
class _StatisticsScreenState extends State<StatisticsScreen> {
  bool _loading = true;
  int _moduleBatteryMode = 0;
  final Set<String> _allDoneIds = {}, _allRemainingIds = {}, _allMismatchIds = {};
  Map<String, Set<String>> _mismatchByModel = {};
  List<_StatBucket> _batteryBuckets = [], _modelBuckets = [];

  @override
  void initState() { super.initState(); _loadStats(); }

  Future<void> _loadStats() async {
    setState(() => _loading = true);
    final statusesMap = await LocalDb.instance.getAllStatusesMap();
    final active = statusesMap.values.where((s) => !s.isDeleted).toList();
    final Map<String, Map<String, int>> doneBatFreqByBaseCode = {};
    for (final s in active) {
      final baseCode = StatisticsScreen.normalizeLegendBaseCode(s.lampModel);
      final parsed = AwexModelCatalog.parseModelEntry(s.lampModel);
      final normCap = AwexModelCatalog.normalizeBatteryToMah(s.batteryCapacity.trim().isNotEmpty ? s.batteryCapacity : parsed.batteryCapacity);
      if (baseCode.isNotEmpty && normCap.isNotEmpty) {
        final freq = doneBatFreqByBaseCode.putIfAbsent(baseCode, () => <String, int>{});
        freq[normCap] = (freq[normCap] ?? 0) + 1;
      }
    }
    String resolveBatteryLabel(LampStatus s, ParsedModelEntry parsed, String baseCode, String tech) {
      final direct = AwexModelCatalog.normalizeBatteryToMah(s.batteryCapacity);
      if (direct.isNotEmpty) return '$direct • $tech';
      final commentHint = StatisticsScreen.extractBatteryHintFromComment(s.comment);
      if (commentHint.capMah.isNotEmpty) {
        final effTech = commentHint.tech.isNotEmpty ? commentHint.tech : tech;
        return '${commentHint.capMah} • $effTech';
      }
      final fromModel = AwexModelCatalog.normalizeBatteryToMah(parsed.batteryCapacity);
      if (fromModel.isNotEmpty) return '$fromModel • $tech';
      final freq = doneBatFreqByBaseCode[baseCode];
      if (freq != null && freq.isNotEmpty) {
        final best = freq.entries.reduce((a, b) => a.value >= b.value ? a : b);
        return '${best.key} (szac.) • $tech';
      }
      return 'Nieokreślona bateria • $tech';
    }
    final Map<String, _StatBucket> batMap = {}, modMap = {};
    _allDoneIds.clear(); _allRemainingIds.clear();
    for (final s in active) {
      final parsed = AwexModelCatalog.parseModelEntry(s.lampModel);
      final baseCode = StatisticsScreen.normalizeLegendBaseCode(s.lampModel);
      final tech = StatisticsScreen.extractBatteryTech(s);
      final batLabel = resolveBatteryLabel(s, parsed, baseCode, tech);
      final normId = _normStatId(s.actualId.trim().isNotEmpty && s.actualId.trim().toLowerCase() != 'brak' ? s.actualId : s.baseId);
      final keyId = normId.isNotEmpty ? normId : 'IDL_${s.idl}';
      final bool countAsRemaining = !s.hasBattery && (
        _moduleBatteryMode == 2
            ? true
            : (_moduleBatteryMode == 1 ? s.hasModule : !s.hasModule)
      );
      if (s.hasBattery) { _allDoneIds.add(keyId); } else if (countAsRemaining) { _allRemainingIds.add(keyId); }
      final bBucket = batMap.putIfAbsent(batLabel, () => _StatBucket(key: batLabel, title: batLabel, isSpecialTech: tech.toUpperCase() != 'NIMH'));
      if (s.hasBattery) { bBucket.doneIds.add(keyId); } else if (countAsRemaining) { bBucket.remainingIds.add(keyId); }
      final modKey = baseCode.isNotEmpty ? baseCode : 'INNE';
      final fullName = StatisticsScreen.legendDescriptions[baseCode] ?? (parsed.fullName.isNotEmpty ? parsed.fullName : 'Brak przypisanego modelu');
      final mBucket = modMap.putIfAbsent(modKey, () => _StatBucket(key: modKey, title: baseCode.isNotEmpty ? baseCode : 'Nieznany', subtitle: fullName, symbol: baseCode));
      if (s.hasBattery) { mBucket.doneIds.add(keyId); } else if (countAsRemaining) { mBucket.remainingIds.add(keyId); }
      final prev = mBucket.batteryBreakdown[batLabel] ?? (done: 0, remaining: 0);
      mBucket.batteryBreakdown[batLabel] = (done: prev.done + (s.hasBattery ? 1 : 0), remaining: prev.remaining + (countAsRemaining ? 1 : 0));
    }
    final modList = modMap.values.toList()..sort((a, b) {
      final ia = StatisticsScreen.legendOrder.indexOf(a.symbol), ib = StatisticsScreen.legendOrder.indexOf(b.symbol);
      if (ia >= 0 && ib >= 0) return ia.compareTo(ib);
      if (ia >= 0) return -1; if (ib >= 0) return 1;
      return b.total.compareTo(a.total);
    });
    final consistency = StatisticsScreen.analyzeModelBatteryConsistency(active);
    if (!mounted) return;
    setState(() {
      _allMismatchIds..clear()..addAll(consistency.allMismatchIds);
      _mismatchByModel = consistency.mismatchIdsByModel;
      _batteryBuckets = batMap.values.toList()..sort((a, b) => b.total.compareTo(a.total));
      _modelBuckets = modList; _loading = false;
    });
  }

  void _openOnMap(String label, Set<String> ids) {
    final cleanIds = ids.where((id) => !id.startsWith('IDL_')).toSet();
    if (cleanIds.isEmpty) { ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Brak opraw z przypisanym numerem na planie w tej grupie.'))); return; }
    Navigator.of(context).pop(StatMapFilterResult(title: label, normIds: cleanIds));
  }
  Widget _buildDualProgressBar({required String groupTitle, required Set<String> doneIds, required Set<String> remainingIds, double height = 30}) {
    final done = doneIds.length, remaining = remainingIds.length, total = done + remaining;
    final double ratio = total > 0 ? (done / total).clamp(0.0, 1.0) : 0.0;
    final int doneFlex = total == 0 ? 1 : (ratio * 1000).round().clamp(0, 1000);
    final int remFlex = total == 0 ? 1 : (1000 - doneFlex);
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: Container(
        height: height,
        decoration: BoxDecoration(border: Border.all(color: Colors.grey.shade400, width: 1), borderRadius: BorderRadius.circular(8)),
        child: Row(children: [
          if (done > 0 || total == 0)
            Expanded(flex: doneFlex == 0 ? 1 : doneFlex, child: InkWell(onTap: done > 0 ? () => _openOnMap('$groupTitle — zrobione ($done)', doneIds) : null, child: Container(color: Colors.green.shade600, alignment: Alignment.center, padding: const EdgeInsets.symmetric(horizontal: 6), child: Text('$done', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 13))))),
          if (remaining > 0 || total == 0)
            Expanded(flex: remFlex == 0 ? 1 : remFlex, child: InkWell(onTap: remaining > 0 ? () => _openOnMap('$groupTitle — do zrobienia ($remaining)', remainingIds) : null, child: Container(color: Colors.amber.shade700, alignment: Alignment.center, padding: const EdgeInsets.symmetric(horizontal: 6), child: Text('$remaining', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 13))))),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final totalAll = _allDoneIds.length + _allRemainingIds.length;
    return Scaffold(
      appBar: AppBar(title: const Text('Statystyka wymiany baterii'), actions: [
        IconButton(tooltip: 'Bilans dzisiejszy', icon: const Icon(Icons.today), onPressed: () async { final res = await StatisticsScreen.showDailySummaryDialog(context); if (res != null && mounted) Navigator.of(context).pop(res); }),
        IconButton(tooltip: 'Odśwież', icon: const Icon(Icons.refresh), onPressed: _loading ? null : _loadStats),
      ]),
      body: _loading ? const Center(child: CircularProgressIndicator()) : ListView(
        padding: EdgeInsets.fromLTRB(16, 12, 16, 24 + MediaQuery.of(context).viewPadding.bottom),
        children: [
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: SegmentedButton<int>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment<int>(value: 0, label: Text('Bez samych modułów', style: TextStyle(fontSize: 11.5), textAlign: TextAlign.center)),
                ButtonSegment<int>(value: 1, label: Text('Tylko moduł', style: TextStyle(fontSize: 11.5), textAlign: TextAlign.center)),
                ButtonSegment<int>(value: 2, label: Text('Wszystkie', style: TextStyle(fontSize: 11.5), textAlign: TextAlign.center)),
              ],
              selected: {_moduleBatteryMode},
              onSelectionChanged: (sel) {
                if (sel.isEmpty) return;
                setState(() => _moduleBatteryMode = sel.first);
                _loadStats();
              },
            ),
          ),
          Card(child: Padding(padding: const EdgeInsets.all(12), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [const Text('Postęp całkowity (dotknij pasek)', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15)), Text('Razem: $totalAll', style: const TextStyle(fontWeight: FontWeight.w700))]),
            const SizedBox(height: 8),
            _buildDualProgressBar(groupTitle: 'Wszystkie oprawy', doneIds: _allDoneIds, remainingIds: _allRemainingIds, height: 34),
            const SizedBox(height: 6),
            Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
              Text('● Wymienione (lewa): ${_allDoneIds.length}', style: TextStyle(fontSize: 12, color: Colors.green.shade800, fontWeight: FontWeight.w600)),
              Text('● Do wymiany (prawa): ${_allRemainingIds.length}', style: TextStyle(fontSize: 12, color: Colors.amber.shade900, fontWeight: FontWeight.w600)),
            ]),
          ]))),
          if (_allMismatchIds.isNotEmpty) ...[
            const SizedBox(height: 10),
            Card(
              color: Colors.red.shade50,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10), side: BorderSide(color: Colors.red.shade400, width: 1.5)),
              child: InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: () => _openOnMap('Rozbieżności model ↔ bateria (${_allMismatchIds.length})', _allMismatchIds),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Row(
                    children: [
                      Icon(Icons.warning_amber_rounded, color: Colors.red.shade800, size: 26),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('Rozbieżności model ↔ bateria: ${_allMismatchIds.length} szt.', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14, color: Colors.red.shade900)),
                            const SizedBox(height: 2),
                            Text('Dotknij, aby przejrzeć na planie ze strzałkami < > i poprawić lub zaakceptować wyjątek.', style: TextStyle(fontSize: 11, color: Colors.red.shade800)),
                          ],
                        ),
                      ),
                      Icon(Icons.chevron_right, color: Colors.red.shade800),
                    ],
                  ),
                ),
              ),
            ),
          ],
          const SizedBox(height: 12),
          const Text('1. Zapotrzebowanie na baterie (wg pojemności i technologii)', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
          const SizedBox(height: 6),
          ..._batteryBuckets.map((b) => Card(color: b.isSpecialTech ? Colors.deepPurple.shade50 : null, margin: const EdgeInsets.only(bottom: 8), child: Padding(padding: const EdgeInsets.all(10), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [Expanded(child: Text(b.title, style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14, color: b.isSpecialTech ? Colors.deepPurple.shade900 : null))), Text('Suma: ${b.total} szt.', style: TextStyle(fontSize: 12, color: Colors.grey.shade700, fontWeight: FontWeight.w600))]),
            const SizedBox(height: 6),
            _buildDualProgressBar(groupTitle: b.title, doneIds: b.doneIds, remainingIds: b.remainingIds, height: 28),
          ])))),
          const SizedBox(height: 12),
          const Text('2. Modele opraw z legendy (Q1–Y4)', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
          const SizedBox(height: 6),
          ..._modelBuckets.map((m) {
            final breakdownText = m.batteryBreakdown.entries.map((e) => '${e.key}: zrobione ${e.value.done} / zostało ${e.value.remaining}').join('\n');
            return Card(margin: const EdgeInsets.only(bottom: 8), child: Padding(padding: const EdgeInsets.all(10), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Container(width: 48, padding: const EdgeInsets.symmetric(vertical: 4), decoration: BoxDecoration(color: Colors.grey.shade100, borderRadius: BorderRadius.circular(8)), child: Column(children: [SizedBox(width: 36, height: 20, child: CustomPaint(painter: _StatLegendPainter(m.symbol))), const SizedBox(height: 2), Text(m.title, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800))])),
                const SizedBox(width: 10),
                Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [Expanded(child: Row(children: [Text('Model ${m.title}', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14)), if ((_mismatchByModel[m.symbol]?.isNotEmpty ?? false)) ...[const SizedBox(width: 6), InkWell(onTap: () => _openOnMap('Niezgodne baterie: Model ${m.title}', _mismatchByModel[m.symbol]!), child: Container(padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2), decoration: BoxDecoration(color: Colors.red.shade100, borderRadius: BorderRadius.circular(6), border: Border.all(color: Colors.red.shade400)), child: Text('⚠️ ${_mismatchByModel[m.symbol]!.length}', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Colors.red.shade900))))]])), Text('Razem: ${m.total}', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12))]),
                  if (m.subtitle.isNotEmpty) Text(m.subtitle, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, color: Colors.grey.shade700)),
                ])),
              ]),
              const SizedBox(height: 8),
              _buildDualProgressBar(groupTitle: 'Model ${m.title}', doneIds: m.doneIds, remainingIds: m.remainingIds, height: 28),
              if (breakdownText.isNotEmpty) ...[const SizedBox(height: 5), Text(breakdownText, style: TextStyle(fontSize: 11, color: Colors.blueGrey.shade800))],
            ])));
          }),
        ],
      ),
    );
  }
}
class _StatLegendPainter extends CustomPainter {
  final String symbol;
  const _StatLegendPainter(this.symbol);
  @override
  void paint(Canvas canvas, Size size) {
    final cx = size.width / 2, cy = size.height / 2;
    const magenta = Color(0xFFD900D9), green = Color(0xFF10D850);
    final fillM = Paint()..color = magenta..style = PaintingStyle.fill;
    final strokeM = Paint()..color = magenta..style = PaintingStyle.stroke..strokeWidth = 1.6;
    final arrowP = Paint()..color = Colors.black87..style = PaintingStyle.stroke..strokeWidth = 1.3..strokeCap = StrokeCap.round;
    void head(Offset t, Offset d) { final p = Offset(-d.dy, d.dx); canvas.drawLine(t, t - d * 3 + p * 2, arrowP); canvas.drawLine(t, t - d * 3 - p * 2, arrowP); }
    switch (symbol) {
      case 'Q1': case 'Q5': canvas.drawCircle(Offset(cx, cy), 6, fillM); break;
      case 'Q2': canvas.drawLine(Offset(cx - 14, cy), Offset(cx + 14, cy), arrowP); head(Offset(cx - 14, cy), const Offset(-1, 0)); head(Offset(cx + 14, cy), const Offset(1, 0)); canvas.drawCircle(Offset(cx, cy), 5.4, fillM); break;
      case 'Q6': canvas.drawLine(Offset(cx - 13, cy), Offset(cx + 13, cy), arrowP); canvas.drawLine(Offset(cx, cy - 9), Offset(cx, cy + 9), arrowP); head(Offset(cx - 13, cy), const Offset(-1, 0)); head(Offset(cx + 13, cy), const Offset(1, 0)); head(Offset(cx, cy - 9), const Offset(0, -1)); head(Offset(cx, cy + 9), const Offset(0, 1)); canvas.drawCircle(Offset(cx, cy), 5, fillM); break;
      case 'R1': canvas.drawArc(Rect.fromCircle(center: Offset(cx, cy), radius: 6), 0.55, 5.18, true, fillM); break;
      case 'H1': canvas.drawRect(Rect.fromCenter(center: Offset(cx, cy), width: 19, height: 10), strokeM); canvas.drawLine(Offset(cx - 6, cy), Offset(cx + 6, cy), strokeM); break;
      case 'H3': canvas.drawRect(Rect.fromCenter(center: Offset(cx, cy), width: 19, height: 10), strokeM); canvas.drawCircle(Offset(cx - 4.5, cy), 1.3, fillM); canvas.drawCircle(Offset(cx, cy), 1.3, fillM); canvas.drawCircle(Offset(cx + 4.5, cy), 1.3, fillM); break;
      case 'P2': canvas.drawRect(Rect.fromCenter(center: Offset(cx, cy), width: 19, height: 10), strokeM); canvas.drawLine(Offset(cx - 9.5, cy), Offset(cx + 9.5, cy), strokeM); break;
      case 'P4': final path = Path()..moveTo(cx - 6, cy - 5.5)..lineTo(cx + 6, cy - 5.5)..lineTo(cx + 8, cy + 5.5)..lineTo(cx - 8, cy + 5.5)..close(); canvas.drawPath(path, strokeM); canvas.drawLine(Offset(cx - 3, cy - 5.5), Offset(cx - 3.6, cy + 5.5), strokeM); canvas.drawLine(Offset(cx, cy - 5.5), Offset(cx, cy + 5.5), strokeM); canvas.drawLine(Offset(cx + 3, cy - 5.5), Offset(cx + 3.6, cy + 5.5), strokeM); break;
      case 'Y2': case 'Y3': case 'Y4':
        canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromCenter(center: Offset(cx, cy), width: 21, height: 12), const Radius.circular(1.5)), Paint()..color = green);
        canvas.drawRect(Rect.fromLTWH(cx - 3.8, cy - 4.2, 7.6, 8.4), Paint()..color = Colors.white);
        if (symbol == 'Y2' || symbol == 'Y4') { canvas.drawLine(Offset(cx - 14, cy), Offset(cx - 11, cy), arrowP); head(Offset(cx - 14, cy), const Offset(-1, 0)); }
        if (symbol == 'Y3' || symbol == 'Y4') { canvas.drawLine(Offset(cx + 11, cy), Offset(cx + 14, cy), arrowP); head(Offset(cx + 14, cy), const Offset(1, 0)); }
        break;
      default: canvas.drawCircle(Offset(cx, cy), 4.5, strokeM); break;
    }
  }
  @override
  bool shouldRepaint(covariant _StatLegendPainter oldDelegate) => oldDelegate.symbol != symbol;
}

String _normStatId(String raw) => raw.trim().toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');
