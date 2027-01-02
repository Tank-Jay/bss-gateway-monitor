// ══════════════════════════════════════════════════════════════
//  test_report.dart - the Station Test report as a PDF
// ══════════════════════════════════════════════════════════════

import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import 'site_test.dart';
import 'testkit.dart';

class TestReport {
  final String stationId, firmware, masterVersion, engineer, notes, appVersion;
  final DateTime at;
  final Verdict verdict;
  final List<String> missing;
  final List<ReportSection> sections;

  const TestReport({
    required this.stationId,
    required this.firmware,
    required this.masterVersion,
    required this.engineer,
    required this.notes,
    required this.appVersion,
    required this.at,
    required this.verdict,
    required this.missing,
    required this.sections,
  });

  static String _two(int n) => n.toString().padLeft(2, '0');

  String get fileName =>
      '${stationId.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_')}_Test_Report_'
      '${at.year}${_two(at.month)}${_two(at.day)}_${_two(at.hour)}${_two(at.minute)}.pdf';

  String get dateText => '${_two(at.day)}-${_two(at.month)}-${at.year} '
      '${_two(at.hour)}:${_two(at.minute)}';

  int count(CheckStatus s) => sections.fold(
      0, (n, sec) => n + sec.rows.where((r) => r.status == s).length);

  Future<Uint8List> toPdf() async {
    Future<pw.Font> font(String n) async =>
        pw.Font.ttf(await rootBundle.load('assets/fonts/Inter-$n.ttf'));
    final theme = pw.ThemeData.withFont(
        base: await font('Regular'), bold: await font('Bold'));

    PdfColor color(CheckStatus s) => switch (s) {
          CheckStatus.pass => PdfColors.green800,
          CheckStatus.fail => PdfColors.red800,
          CheckStatus.warn => PdfColors.orange800,
          _ => PdfColors.grey600,
        };
    final vColor = switch (verdict) {
      Verdict.pass => PdfColors.green800,
      Verdict.fail => PdfColors.red800,
      Verdict.incomplete => PdfColors.orange800,
    };
    final bold = pw.TextStyle(fontWeight: pw.FontWeight.bold);
    pw.Widget cell(String t, {pw.TextStyle? style}) => pw.Padding(
        padding: const pw.EdgeInsets.symmetric(horizontal: 6, vertical: 4),
        child: pw.Text(t, style: (style ?? const pw.TextStyle()).copyWith(fontSize: 9)));
    pw.TableRow fact(String k, String v) => pw.TableRow(children: [
          cell(k, style: const pw.TextStyle(color: PdfColors.grey700)),
          cell(v.isEmpty ? '-' : v, style: bold),
        ]);

    final doc = pw.Document(
        title: 'Station Test Report $stationId', author: engineer);
    doc.addPage(pw.MultiPage(
      theme: theme,
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.all(36),
      footer: (c) => pw.Align(
          alignment: pw.Alignment.centerRight,
          child: pw.Text('$stationId  $dateText   Page ${c.pageNumber} of ${c.pagesCount}',
              style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey600))),
      build: (_) => [
        pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Text('Station Test Report', style: bold.copyWith(fontSize: 20)),
              pw.Container(
                padding: const pw.EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                color: vColor,
                child: pw.Text(verdict.label,
                    style: bold.copyWith(fontSize: 14, color: PdfColors.white)),
              ),
            ]),
        pw.SizedBox(height: 12),
        pw.Table(
            columnWidths: const {
              0: pw.FixedColumnWidth(110),
              1: pw.FlexColumnWidth()
            },
            children: [
              fact('Station', stationId),
              fact('Date', dateText),
              fact('Engineer', engineer),
              fact('Station firmware', firmware),
              fact('Master firmware', masterVersion),
              fact('App version', appVersion),
              fact(
                  'Result',
                  '${count(CheckStatus.pass)} passed, '
                      '${count(CheckStatus.fail)} failed, '
                      '${count(CheckStatus.warn)} warnings, '
                      '${count(CheckStatus.skip)} not tested'),
            ]),
        if (missing.isNotEmpty) ...[
          pw.SizedBox(height: 8),
          pw.Text('Still to do', style: bold.copyWith(fontSize: 10)),
          for (final m in missing)
            pw.Text('- $m', style: const pw.TextStyle(fontSize: 9)),
        ],
        for (final s in sections) ...[
          pw.SizedBox(height: 14),
          pw.Text(s.title, style: bold.copyWith(fontSize: 12)),
          pw.SizedBox(height: 4),
          pw.Table(
            border: pw.TableBorder.all(color: PdfColors.grey300, width: 0.5),
            columnWidths: const {
              0: pw.FlexColumnWidth(3),
              1: pw.FixedColumnWidth(70),
              2: pw.FlexColumnWidth(5),
            },
            children: [
              pw.TableRow(
                  repeat: true,
                  decoration: const pw.BoxDecoration(color: PdfColors.grey200),
                  children: [
                    cell('Check', style: bold),
                    cell('Result', style: bold),
                    cell('Detail', style: bold),
                  ]),
              for (final r in s.rows)
                pw.TableRow(children: [
                  cell(r.name),
                  cell(
                      r.status == CheckStatus.skip
                          ? 'NOT TESTED'
                          : r.status.label,
                      style: bold.copyWith(color: color(r.status))),
                  cell(r.detail),
                ]),
            ],
          ),
        ],
        if (notes.trim().isNotEmpty) ...[
          pw.SizedBox(height: 14),
          pw.Text('Notes', style: bold.copyWith(fontSize: 12)),
          pw.SizedBox(height: 4),
          pw.Text(notes.trim(), style: const pw.TextStyle(fontSize: 9)),
        ],
      ],
    ));
    return doc.save();
  }
}
