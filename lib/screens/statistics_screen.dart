import 'package:flutter/material.dart';
import '../models/lamp_record.dart';
import '../services/awex_model_catalog.dart';
import '../services/local_db.dart';

class StatisticsScreen extends StatefulWidget {
  const StatisticsScreen({super.key});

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

  static Future<void> showDailySummaryDialog(BuildContext context) async {
    final now = DateTime.now();
    final statusesMap = await LocalDb.instance.getAllStatusesMap();
    final active = statusesMap.values.where((s) => !s.isDeleted).toList();
    int todayAllOps = 0, todayBatteries = 0, todayModules = 0;
    final Map<String, int> todayBatByType = {};

    for (final s in active) {
      if (!isTodayDateString(s.updatedAt, now)) continue;
      todayAllOps++;
      if (s.hasModule) todayModules++;
      if (s.hasBattery) {
        todayBatteries++;
        final parsed = AwexModelCatalog.parseModelEntry(s.lampModel);
        final cap = AwexModelCatalog.normalizeBatteryToMah(
          s.batteryCapacity.trim().isNotEmpty ? s.batteryCapacity : parsed.batteryCapacity,
        );
        final tech = extractBatteryTech(s);
        final label = '${cap.isNotEmpty ? cap : "Nieokreślona"} ($tech)';
        todayBatByType[label] = (todayBatByType[label] ?? 0) + 1;
      }
    }
    final sortedTypes = todayBatByType.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    if (!context.mounted) return;

    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Row(
          children: [
            Icon(Icons.today, color: Colors.indigo.shade700),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Bilans dnia (${now.day.toString().padLeft(2, '0')}.${now.month.toString().padLeft(2, '0')}.${now.year})',
                style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Colors.green.shade50,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.green.shade300),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Wymienione baterie dzisiaj: $todayBatteries szt.', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15, color: Colors.green.shade900)),
                    const SizedBox(height: 4),
                    Text('Wszystkie obsłużone oprawy dzisiaj: $todayAllOps szt.', style: const TextStyle(fontSize: 13)),
                    if (todayModules > 0) Text('Wymienione moduły dzisiaj: $todayModules szt.', style: const TextStyle(fontSize: 13)),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              const Text('Zużyte baterie dzisiaj (wg typu i technologii):', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
              const SizedBox(height: 6),
              if (sortedTypes.isEmpty)
                Text('Brak zapisanych wymian baterii z dzisiejszą datą.', style: TextStyle(fontSize: 12, color: Colors.grey.shade700))
              else
                ...sortedTypes.map((e) => Padding(
                      padding: const EdgeInsets.symmetric(vertical: 3),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Expanded(child: Text('• ${e.key}', style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600))),
                          Text('${e.value} szt.', style: const TextStyle(fontSize: 13, fontWeight: FontWeight.bold)),
                        ],
                      ),
                    )),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.of(ctx).pop();
              Navigator.of(context).push(MaterialPageRoute(builder: (_) => const StatisticsScreen()));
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
  int done = 0, remaining = 0;
  final Map<String, ({int done, int remaining})> batteryBreakdown = {};
  _StatBucket({required this.key, required this.title, this.subtitle = '', this.symbol = '', this.isSpecialTech = false});
  int get total => done + remaining;
}

class _StatisticsScreenState extends State<StatisticsScreen> {
  bool _loading = true;
  int _totalDone = 0, _totalRemaining = 0;
  List<_StatBucket> _batteryBuckets = [], _modelBuckets = [];

  @override
  void initState() {
    super.initState();
    _loadStats();
  }

  Future<void> _loadStats() async {
    setState(() => _loading = true);
    final statusesMap = await LocalDb.instance.getAllStatusesMap();
    final active = statusesMap.values.where((s) => !s.isDeleted).toList();
    final Map<String, Map<String, int>> doneBatFreqByBaseCode = {};
    for (final s in active) {
      final parsed = AwexModelCatalog.parseModelEntry(s.lampModel);
      final rawCode = parsed.code.isNotEmpty ? parsed.code : (AwexModelCatalog.extractPlanModelCode(s.lampModel) ?? '');
      final baseCode = AwexModelCatalog.baseCodeFromPlanCode(rawCode);
      final normCap = AwexModelCatalog.normalizeBatteryToMah(s.batteryCapacity.trim().isNotEmpty ? s.batteryCapacity : parsed.batteryCapacity);
      if (baseCode.isNotEmpty && normCap.isNotEmpty) {
        final freq = doneBatFreqByBaseCode.putIfAbsent(baseCode, () => <String, int>{});
        freq[normCap] = (freq[normCap] ?? 0) + 1;
      }
    }
    String resolveBatteryLabel(LampStatus s, ParsedModelEntry parsed, String baseCode, String tech) {
      final direct = AwexModelCatalog.normalizeBatteryToMah(s.batteryCapacity);
      if (direct.isNotEmpty) return '$direct • $tech';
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
    int allDone = 0, allRem = 0;
    for (final s in active) {
      final parsed = AwexModelCatalog.parseModelEntry(s.lampModel);
      final rawCode = parsed.code.isNotEmpty ? parsed.code : (AwexModelCatalog.extractPlanModelCode(s.lampModel) ?? '');
      final baseCode = AwexModelCatalog.baseCodeFromPlanCode(rawCode);
      final tech = StatisticsScreen.extractBatteryTech(s);
      final bool isSpecial = tech.toUpperCase() != 'NIMH';
      final batLabel = resolveBatteryLabel(s, parsed, baseCode, tech);
      if (s.hasBattery) { allDone++; } else { allRem++; }
      final bBucket = batMap.putIfAbsent(batLabel, () => _StatBucket(key: batLabel, title: batLabel, isSpecialTech: isSpecial));
      if (s.hasBattery) { bBucket.done++; } else { bBucket.remaining++; }
      final modKey = rawCode.isNotEmpty ? rawCode : (parsed.fullName.isNotEmpty ? parsed.fullName : 'Brak modelu');
      final fullName = parsed.fullName.isNotEmpty ? parsed.fullName : (AwexModelCatalog.codeToFullName[baseCode] ?? '');
      final mBucket = modMap.putIfAbsent(modKey, () => _StatBucket(key: modKey, title: rawCode.isNotEmpty ? rawCode : 'Nieznany', subtitle: fullName, symbol: baseCode));
      if (s.hasBattery) { mBucket.done++; } else { mBucket.remaining++; }
      final prev = mBucket.batteryBreakdown[batLabel] ?? (done: 0, remaining: 0);
      mBucket.batteryBreakdown[batLabel] = (done: prev.done + (s.hasBattery ? 1 : 0), remaining: prev.remaining + (s.hasBattery ? 0 : 1));
    }
    if (!mounted) return;
    setState(() {
      _totalDone = allDone; _totalRemaining = allRem;
      _batteryBuckets = batMap.values.toList()..sort((a, b) => b.total.compareTo(a.total));
      _modelBuckets = modMap.values.toList()..sort((a, b) => b.total.compareTo(a.total));
      _loading = false;
    });
  }

  Widget _buildDualProgressBar({required int done, required int remaining, double height = 30}) {
    final total = done + remaining;
    final double ratio = total > 0 ? (done / total).clamp(0.0, 1.0) : 0.0;
    final int doneFlex = total == 0 ? 1 : (ratio * 1000).round().clamp(0, 1000);
    final int remFlex = total == 0 ? 1 : (1000 - doneFlex);
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: Container(
        height: height,
        decoration: BoxDecoration(border: Border.all(color: Colors.grey.shade400, width: 1), borderRadius: BorderRadius.circular(8)),
        child: Row(
          children: [
            if (done > 0 || total == 0)
              Expanded(flex: doneFlex == 0 ? 1 : doneFlex, child: Container(color: Colors.green.shade600, alignment: Alignment.center, padding: const EdgeInsets.symmetric(horizontal: 6), child: Text('$done', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 13)))),
            if (remaining > 0 || total == 0)
              Expanded(flex: remFlex == 0 ? 1 : remFlex, child: Container(color: Colors.amber.shade700, alignment: Alignment.center, padding: const EdgeInsets.symmetric(horizontal: 6), child: Text('$remaining', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 13)))),
          ],
        ),
      ),
    );
  }
  @override
  Widget build(BuildContext context) {
    final totalAll = _totalDone + _totalRemaining;
    return Scaffold(
      appBar: AppBar(title: const Text('Statystyka wymiany baterii'), actions: [
        IconButton(tooltip: 'Bilans dzisiejszy', icon: const Icon(Icons.today), onPressed: () => StatisticsScreen.showDailySummaryDialog(context)),
        IconButton(tooltip: 'Odśwież', icon: const Icon(Icons.refresh), onPressed: _loading ? null : _loadStats),
      ]),
      body: _loading ? const Center(child: CircularProgressIndicator()) : ListView(
        padding: EdgeInsets.fromLTRB(16, 12, 16, 24 + MediaQuery.of(context).viewPadding.bottom),
        children: [
          Card(child: Padding(padding: const EdgeInsets.all(12), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [const Text('Postęp całkowity (aktywne oprawy)', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15)), Text('Razem: $totalAll', style: const TextStyle(fontWeight: FontWeight.w700))]),
            const SizedBox(height: 8),
            _buildDualProgressBar(done: _totalDone, remaining: _totalRemaining, height: 34),
            const SizedBox(height: 6),
            Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
              Text('● Wymienione (lewa): $_totalDone', style: TextStyle(fontSize: 12, color: Colors.green.shade800, fontWeight: FontWeight.w600)),
              Text('● Do wymiany (prawa): $_totalRemaining', style: TextStyle(fontSize: 12, color: Colors.amber.shade900, fontWeight: FontWeight.w600)),
            ]),
          ]))),
          const SizedBox(height: 12),
          const Text('1. Zapotrzebowanie na baterie (wg pojemności i technologii)', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
          const SizedBox(height: 6),
          ..._batteryBuckets.map((b) => Card(color: b.isSpecialTech ? Colors.deepPurple.shade50 : null, margin: const EdgeInsets.only(bottom: 8), child: Padding(padding: const EdgeInsets.all(10), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [Expanded(child: Text(b.title, style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14, color: b.isSpecialTech ? Colors.deepPurple.shade900 : null))), Text('Suma: ${b.total} szt.', style: TextStyle(fontSize: 12, color: Colors.grey.shade700, fontWeight: FontWeight.w600))]),
            const SizedBox(height: 6),
            _buildDualProgressBar(done: b.done, remaining: b.remaining, height: 28),
          ])))),
          const SizedBox(height: 12),
          const Text('2. Modele opraw z legendy (wg typu oprawy)', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
          const SizedBox(height: 6),
          ..._modelBuckets.map((m) {
            final breakdownText = m.batteryBreakdown.entries.map((e) => '${e.key}: zrobione ${e.value.done} / zostało ${e.value.remaining}').join('\n');
            return Card(margin: const EdgeInsets.only(bottom: 8), child: Padding(padding: const EdgeInsets.all(10), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Container(width: 48, padding: const EdgeInsets.symmetric(vertical: 4), decoration: BoxDecoration(color: Colors.grey.shade100, borderRadius: BorderRadius.circular(8)), child: Column(children: [
                  SizedBox(width: 36, height: 20, child: CustomPaint(painter: _StatLegendPainter(m.symbol))),
                  const SizedBox(height: 2),
                  Text(m.title, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800)),
                ])),
                const SizedBox(width: 10),
                Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [Text('Model ${m.title}', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14)), Text('Razem: ${m.total}', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12))]),
                  if (m.subtitle.isNotEmpty) Text(m.subtitle, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, color: Colors.grey.shade700)),
                ])),
              ]),
              const SizedBox(height: 8),
              _buildDualProgressBar(done: m.done, remaining: m.remaining, height: 28),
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
