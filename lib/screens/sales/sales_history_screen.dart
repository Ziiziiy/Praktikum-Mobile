import 'package:flutter/material.dart';

import '../../core/constants/page_colors.dart';
import '../../core/utils/formatters.dart';
import '../../models/sale_model.dart';
import '../../services/db_helper.dart';
import '../../services/sale_service.dart';
import '../../services/sync_service.dart';
import '../../services/time_service.dart';
import '../../widgets/empty_state.dart';
import '../settings/time_settings_screen.dart';

/// Riwayat penjualan dari SQLite: milik perangkat ini (termasuk yang belum
/// terkirim) dan penjualan perangkat lain yang sudah ditarik dari server.
/// Dikelompokkan per hari pada zona waktu pilihan pengguna.
class SalesHistoryScreen extends StatefulWidget {
  const SalesHistoryScreen({super.key});

  @override
  State<SalesHistoryScreen> createState() => _SalesHistoryScreenState();
}

class _SalesHistoryScreenState extends State<SalesHistoryScreen> {
  static const _pageSize = 50;

  List<SaleModel> _sales = const [];
  bool _loaded = false;
  bool _hasMore = false;
  int _pending = 0;
  int _rejected = 0;
  ({int count, int total}) _today = (count: 0, total: 0);

  @override
  void initState() {
    super.initState();
    SyncService.instance.salesChanged.addListener(_load);
    TimeService.instance.displayZone.addListener(_load);
    _load();
    SyncService.instance.syncAll(); // tarik penjualan terbaru saat dibuka
  }

  @override
  void dispose() {
    SyncService.instance.salesChanged.removeListener(_load);
    TimeService.instance.displayZone.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    final db = DbHelper.instance;
    final startOfDay = SaleModel.normalizeIso(
      TimeService.startOfDayUtc(
        TimeService.instance.displayZone.value,
        DateTime.now().toUtc(),
      ),
    );

    final sales = await db.getSales(limit: _pageSize);
    final today = await db.getSalesSince(startOfDay);
    final pending = await db.countAllPendingSales();
    final rejected = await db.countRejectedSales();
    if (!mounted) return;

    setState(() {
      _sales = sales;
      _hasMore = sales.length == _pageSize;
      _today = today;
      _pending = pending;
      _rejected = rejected;
      _loaded = true;
    });
  }

  Future<void> _loadMore() async {
    final more = await DbHelper.instance.getSales(
      limit: _pageSize,
      offset: _sales.length,
    );
    if (!mounted) return;
    setState(() {
      _sales = [..._sales, ...more];
      _hasMore = more.length == _pageSize;
    });
  }

  Future<void> _refresh() async {
    final report = await SyncService.instance.syncAll();
    await _load();
    if (!mounted) return;
    if (report.error != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Sinkronisasi gagal: ${report.error}')),
      );
    }
  }

  // ------------------------------------------------------------------
  // Pengelompokan per hari
  // ------------------------------------------------------------------

  String _dayLabel(DateTime wall, DateTime nowWall) {
    final d = DateTime.utc(wall.year, wall.month, wall.day);
    final n = DateTime.utc(nowWall.year, nowWall.month, nowWall.day);
    final diff = n.difference(d).inDays;
    final date = TimeService.formatDate(wall);
    if (diff == 0) return 'Hari ini · $date';
    if (diff == 1) return 'Kemarin · $date';
    return date;
  }

  /// Daftar campuran: String (judul hari) dan SaleModel.
  List<Object> _rows() {
    final zone = TimeService.instance.displayZone.value;
    final nowWall = TimeService.toZone(DateTime.now().toUtc(), zone);
    final rows = <Object>[];
    String? last;
    for (final s in _sales) {
      final utc = DateTime.tryParse(s.soldAt)?.toUtc();
      final label =
          utc == null ? '-' : _dayLabel(TimeService.toZone(utc, zone), nowWall);
      if (label != last) {
        rows.add(label);
        last = label;
      }
      rows.add(s);
    }
    return rows;
  }

  /// "12.27 WITA"
  String _timeText(String iso) {
    final utc = DateTime.tryParse(iso)?.toUtc();
    if (utc == null) return '-';
    final zone = TimeService.instance.displayZone.value;
    return '${TimeService.formatHm(TimeService.toZone(utc, zone))} '
        '${TimeService.abbreviation(zone, utc)}';
  }

  // ------------------------------------------------------------------
  // Rincian transaksi (termasuk konversi ke semua zona)
  // ------------------------------------------------------------------

  Future<void> _onTapSale(SaleModel s) async {
    final current = TimeService.instance.displayZone.value;
    final action = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: SalesHistoryColors.surface,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${s.productName} × ${s.qty}',
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '${s.qty} × ${Formatters.rupiah(s.unitPrice)} = '
                '${Formatters.rupiah(s.total)}',
                style: const TextStyle(color: SalesHistoryColors.textSecondary),
              ),
              const SizedBox(height: 16),
              const Text(
                'Waktu input',
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  color: SalesHistoryColors.yellow,
                ),
              ),
              const SizedBox(height: 8),
              for (final z in AppZone.values)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 5),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          TimeService.zoneName(z),
                          style: TextStyle(
                            fontWeight: z == current
                                ? FontWeight.w800
                                : FontWeight.w400,
                            color: z == current
                                ? SalesHistoryColors.yellow
                                : SalesHistoryColors.textSecondary,
                          ),
                        ),
                      ),
                      Text(
                        TimeService.instance.formatIso(s.soldAt, zone: z),
                        style: TextStyle(
                          fontWeight:
                              z == current ? FontWeight.w800 : FontWeight.w400,
                        ),
                      ),
                    ],
                  ),
                ),
              if (s.isRejected) ...[
                const Divider(height: 28),
                Text(
                  'Ditolak server: ${s.syncError}',
                  style: const TextStyle(color: SalesHistoryColors.error),
                ),
                const SizedBox(height: 4),
                const Text(
                  'Stok tidak berkurang untuk penjualan ini.',
                  style: TextStyle(color: SalesHistoryColors.textSecondary),
                ),
                const SizedBox(height: 8),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(
                    Icons.refresh_rounded,
                    color: SalesHistoryColors.yellow,
                  ),
                  title: const Text('Kirim ulang'),
                  onTap: () => Navigator.of(ctx).pop('retry'),
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(
                    Icons.delete_outline_rounded,
                    color: SalesHistoryColors.error,
                  ),
                  title: const Text('Hapus dari perangkat'),
                  onTap: () => Navigator.of(ctx).pop('delete'),
                ),
              ],
            ],
          ),
        ),
      ),
    );
    if (action == 'retry') {
      await SaleService.instance.retry(s.id);
    } else if (action == 'delete') {
      await SaleService.instance.discardRejected(s.id);
    }
  }

  // ------------------------------------------------------------------
  // Tampilan
  // ------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final rows = _rows();
    return Scaffold(
      backgroundColor: SalesHistoryColors.background,
      appBar: AppBar(
        backgroundColor: SalesHistoryColors.appBar,title: const Text('Riwayat Penjualan')),
      body: !_loaded
          ? const Center(
              child: CircularProgressIndicator(color: SalesHistoryColors.yellow),
            )
          : RefreshIndicator(
              color: SalesHistoryColors.yellow,
              backgroundColor: SalesHistoryColors.surface,
              onRefresh: _refresh,
              child: _sales.isEmpty
                  ? const CustomScrollView(
                      physics: AlwaysScrollableScrollPhysics(),
                      slivers: [
                        SliverFillRemaining(
                          hasScrollBody: false,
                          child: EmptyState(
                            icon: Icons.point_of_sale_rounded,
                            title: 'Belum ada penjualan',
                            message:
                                'Penjualan yang dicatat akan muncul di sini.',
                          ),
                        ),
                      ],
                    )
                  : ListView.builder(
                      physics: const AlwaysScrollableScrollPhysics(),
                      padding: const EdgeInsets.all(16),
                      itemCount: rows.length + 2 + (_hasMore ? 1 : 0),
                      itemBuilder: (context, i) {
                        if (i == 0) return _buildHeader();
                        if (i == 1) return _buildNotices();
                        final idx = i - 2;
                        if (idx == rows.length) {
                          return TextButton(
                            onPressed: _loadMore,
                            child: const Text('Muat lebih banyak'),
                          );
                        }
                        final row = rows[idx];
                        if (row is String) return _DayHeader(label: row);
                        final sale = row as SaleModel;
                        return _SaleTile(
                          sale: sale,
                          timeText: _timeText(sale.soldAt),
                          onTap: () => _onTapSale(sale),
                        );
                      },
                    ),
            ),
    );
  }

  Widget _buildHeader() {
    final zone = TimeService.instance.displayZone.value;
    return Card(
        color: SalesHistoryColors.surface,
      margin: const EdgeInsets.only(bottom: 12),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Penjualan hari ini',
                        style: TextStyle(color: SalesHistoryColors.textSecondary),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        Formatters.rupiah(_today.total),
                        style: const TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w800,
                          color: SalesHistoryColors.yellow,
                        ),
                      ),
                    ],
                  ),
                ),
                Text(
                  '${_today.count} transaksi',
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              ],
            ),
            const SizedBox(height: 12),
            InkWell(
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const TimeSettingsScreen()),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  children: [
                    const Icon(
                      Icons.schedule_rounded,
                      size: 16,
                      color: SalesHistoryColors.textSecondary,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        'Waktu ditampilkan dalam ${TimeService.zoneName(zone)}',
                        style: const TextStyle(
                          fontSize: 12.5,
                          color: SalesHistoryColors.textSecondary,
                        ),
                      ),
                    ),
                    const Icon(
                      Icons.chevron_right_rounded,
                      size: 18,
                      color: SalesHistoryColors.textSecondary,
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildNotices() {
    if (_pending == 0 && _rejected == 0) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        children: [
          if (_pending > 0)
            _Notice(
              color: SalesHistoryColors.yellow,
              text: '$_pending penjualan menunggu dikirim ke server. '
                  'Tarik ke bawah untuk mencoba lagi.',
            ),
          if (_rejected > 0) ...[
            if (_pending > 0) const SizedBox(height: 8),
            _Notice(
              color: SalesHistoryColors.error,
              text: '$_rejected penjualan ditolak server. '
                  'Ketuk untuk melihat rincian, kirim ulang, atau hapus.',
            ),
          ],
        ],
      ),
    );
  }
}

class _DayHeader extends StatelessWidget {
  final String label;
  const _DayHeader({required this.label});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 10, 4, 8),
      child: Text(
        label,
        style: const TextStyle(
          fontWeight: FontWeight.w800,
          color: SalesHistoryColors.textSecondary,
        ),
      ),
    );
  }
}

class _SaleTile extends StatelessWidget {
  final SaleModel sale;
  final String timeText;
  final VoidCallback onTap;

  const _SaleTile({
    required this.sale,
    required this.timeText,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final s = sale;
    final Color statusColor;
    final String statusText;
    if (s.synced) {
      statusColor = SalesHistoryColors.success;
      statusText = 'Terkirim';
    } else if (s.isRejected) {
      statusColor = SalesHistoryColors.error;
      statusText = 'Ditolak';
    } else {
      statusColor = SalesHistoryColors.yellow;
      statusText = 'Menunggu';
    }

    return Card(
        color: SalesHistoryColors.surface,
      margin: const EdgeInsets.only(bottom: 10),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      s.productName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${s.qty} × ${Formatters.rupiah(s.unitPrice)}',
                      style: const TextStyle(
                        fontSize: 12.5,
                        color: SalesHistoryColors.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        const Icon(
                          Icons.schedule_rounded,
                          size: 14,
                          color: SalesHistoryColors.yellow,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          'Diinput $timeText',
                          style: const TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: statusColor.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      statusText,
                      style: TextStyle(
                        color: statusColor,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    Formatters.rupiah(s.total),
                    style: TextStyle(
                      fontWeight: FontWeight.w800,
                      color: s.isRejected
                          ? SalesHistoryColors.textSecondary
                          : SalesHistoryColors.yellow,
                      decoration:
                          s.isRejected ? TextDecoration.lineThrough : null,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Notice extends StatelessWidget {
  final Color color;
  final String text;

  const _Notice({required this.color, required this.text});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.5)),
      ),
      child: Text(text, style: TextStyle(color: color)),
    );
  }
}
