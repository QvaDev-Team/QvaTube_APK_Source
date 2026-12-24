import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_text.dart';
import '../../auth/presentation/providers/auth_controller.dart';
import '../../catalog/application/catalog_providers.dart';
import '../../catalog/domain/catalog_models.dart';
import 'plan_payment_screen.dart';

class PlanScreen extends ConsumerStatefulWidget {
  const PlanScreen({super.key});

  @override
  ConsumerState<PlanScreen> createState() => _PlanScreenState();
}

class _PlanScreenState extends ConsumerState<PlanScreen> {
  static const _pollInterval = Duration(seconds: 4);

  bool _loadingStatus = true;
  bool _checkingStatus = false;
  bool _canceling = false;
  String? _statusError;
  PlanUsage? _usage;
  PendingPlanRequest? _pending;
  ({NotificationItem? notification, PendingPlanRequest request})? _result;
  Timer? _pollTimer;

  @override
  void initState() {
    super.initState();
    _refreshStatus();
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    super.dispose();
  }

  bool get _isVisible =>
      mounted &&
      ModalRoute.of(context)?.isCurrent == true &&
      (WidgetsBinding.instance.lifecycleState ?? AppLifecycleState.resumed) ==
          AppLifecycleState.resumed;

  Future<void> _refreshStatus({bool fromPoll = false}) async {
    if (_checkingStatus || _canceling) return;
    _checkingStatus = true;
    final previous = _pending;
    final api = ref.read(catalogApiProvider);
    try {
      final status = await api.planStatus();
      if (!mounted || (fromPoll && !_isVisible)) return;
      final resolved = previous != null && status.pending == null;
      final notification = resolved
          ? findPlanDecision(
              (await api.notifications(requireHttps: true)).items,
              previous,
            )
          : null;
      if (!mounted || (fromPoll && !_isVisible)) return;
      setState(() {
        _usage = status.usage;
        _pending = status.pending;
        _statusError = null;
        if (resolved) _result = (notification: notification, request: previous);
      });
      if (resolved) {
        ref.invalidate(planUsageProvider);
        ref.invalidate(notificationsProvider);
        unawaited(ref.read(authControllerProvider.notifier).restoreSession());
      }
    } on ApiException catch (error) {
      if (!mounted || fromPoll) return;
      final guest =
          error.statusCode == 401 &&
          !ref.read(authControllerProvider).isAuthenticated;
      setState(() => _statusError = guest ? null : error.message);
    } catch (_) {
      if (!mounted || fromPoll) return;
      setState(
        () => _statusError = 'No se pudo consultar el estado de tu plan.',
      );
    } finally {
      _checkingStatus = false;
      if (mounted) {
        if (_loadingStatus) setState(() => _loadingStatus = false);
        if (_pending == null) {
          _pollTimer?.cancel();
          _pollTimer = null;
        } else {
          _pollTimer ??= Timer.periodic(_pollInterval, (_) {
            if (_isVisible) unawaited(_refreshStatus(fromPoll: true));
          });
        }
      }
    }
  }

  Future<void> _cancelPending() async {
    if (_checkingStatus || _canceling) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Cancelar solicitud'),
        content: const Text(
          '¿Cancelar esta solicitud? Si ya pagaste, conserva la solicitud '
          'y espera el resultado de la revisión.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Seguir esperando'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Cancelar solicitud'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _canceling = true);
    try {
      await ref
          .read(catalogApiProvider)
          .cancelPendingPlan(requireHttps: _pending?.method == 'tropipay');
      if (!mounted) return;
      setState(() {
        _pending = null;
        _loadingStatus = true;
      });
    } on ApiException catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(error.message)));
    } finally {
      if (mounted) setState(() => _canceling = false);
    }
    if (mounted) await _refreshStatus();
  }

  Future<void> _openPayment(PlanInfo plan, PlanPaymentMethod method) async {
    if (_loadingStatus || _checkingStatus) return;
    if (method == PlanPaymentMethod.tropipay) {
      setState(() => _loadingStatus = true);
      await _refreshStatus();
      if (!mounted || _pending != null || _statusError != null) return;
    }
    final outcome = await Navigator.of(context).push<PlanPaymentOutcome>(
      MaterialPageRoute(
        builder: (context) => PlanPaymentScreen(plan: plan, method: method),
      ),
    );
    if (!mounted || outcome == null) return;
    if (outcome.conflict case final message?) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    }
    setState(() {
      _pending = outcome.request;
      _loadingStatus = true;
    });
    await _refreshStatus();
  }

  @override
  Widget build(BuildContext context) {
    final plans = ref.watch(plansProvider);
    final isLoggedIn =
        ref.watch(authControllerProvider).status == AuthStatus.authenticated;

    Widget body;
    if (_loadingStatus) {
      body = const Center(child: CircularProgressIndicator(strokeWidth: 2));
    } else if (_statusError != null && _pending == null) {
      body = Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_statusError!, textAlign: TextAlign.center),
              TextButton(
                onPressed: () {
                  setState(() => _loadingStatus = true);
                  unawaited(_refreshStatus());
                },
                child: const Text('Reintentar'),
              ),
            ],
          ),
        ),
      );
    } else if (_result != null) {
      body = _PaymentResultView(
        notification: _result!.notification,
        request: _result!.request,
        usage: _usage,
        onDone: () => setState(() => _result = null),
      );
    } else if (_pending != null) {
      body = _PendingView(
        pending: _pending!,
        onCancel: _canceling ? null : _cancelPending,
      );
    } else {
      body = RefreshIndicator(
        color: AppColors.accent,
        backgroundColor: AppColors.surface,
        onRefresh: () async {
          ref.invalidate(plansProvider);
          await Future.wait([ref.read(plansProvider.future), _refreshStatus()]);
        },
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 28),
          children: [
            if (_usage != null) ...[
              _CurrentPlanCard(usage: _usage!),
              const SizedBox(height: 20),
            ],
            Text(
              'Elige tu plan',
              style: AppTextStyles.display(fontSize: 22, letterSpacing: 0.5),
            ),
            if (!isLoggedIn) ...[
              const SizedBox(height: 6),
              Text(
                'Inicia sesión para contratar un plan.',
                style: AppTextStyles.body(
                  fontSize: 12.5,
                  color: AppColors.textSecondary,
                ),
              ),
            ],
            const SizedBox(height: 16),
            plans.when(
              loading: () => const Padding(
                padding: EdgeInsets.symmetric(vertical: 24),
                child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
              ),
              error: (error, stack) => Text(
                error is ApiException
                    ? error.message
                    : 'No se pudo cargar el catálogo de planes.',
              ),
              data: (items) => Column(
                children: [
                  for (final plan in items)
                    _PlanCard(
                      plan: plan,
                      isCurrent: _usage?.plan == plan.key,
                      enabled: isLoggedIn,
                      onPay: (method) => _openPayment(plan, method),
                    ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    return Scaffold(
      backgroundColor: AppColors.surface,
      appBar: AppBar(
        leading: IconButton(
          onPressed: () => Navigator.of(context).maybePop(),
          icon: const Icon(Icons.arrow_back),
        ),
        title: const Text('Plan y suscripción'),
      ),
      body: body,
    );
  }
}

class _CurrentPlanCard extends StatelessWidget {
  const _CurrentPlanCard({required this.usage});

  final PlanUsage usage;

  @override
  Widget build(BuildContext context) {
    String quota(String label, int? used, int? limit) {
      if (limit == null) return '$label: ilimitado';
      return '$label: ${used ?? 0}/$limit';
    }

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.surfaceSecondary,
        borderRadius: BorderRadius.circular(AppRadii.lg),
        border: Border.all(color: AppColors.accent.withValues(alpha: 0.5)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Tu plan actual',
            style: AppTextStyles.body(
              fontSize: 11.5,
              color: AppColors.textMuted,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            usage.planName ?? usage.plan ?? 'Gratis',
            style: AppTextStyles.display(fontSize: 18, letterSpacing: 0.3),
          ),
          const SizedBox(height: 8),
          for (final line in [
            quota('Descargas', usage.downloadsUsed, usage.downloadLimit),
            quota(
              'Reproducciones online',
              usage.streamsUsed,
              usage.streamLimit,
            ),
            quota('Música', usage.musicStreamsUsed, usage.musicStreamLimit),
          ])
            Text(
              line,
              style: AppTextStyles.body(
                fontSize: 12,
                color: AppColors.textSecondary,
                height: 1.5,
              ),
            ),
          const SizedBox(height: 4),
          Text(
            'Las cuotas se reinician cada 12 horas.',
            style: AppTextStyles.body(
              fontSize: 10.5,
              color: AppColors.textMuted,
            ),
          ),
        ],
      ),
    );
  }
}

class _PendingView extends StatelessWidget {
  const _PendingView({required this.pending, required this.onCancel});

  final PendingPlanRequest pending;
  final VoidCallback? onCancel;

  @override
  Widget build(BuildContext context) {
    final weeks = pending.weeks ?? 1;
    final weeksNote = pending.method != 'tropipay' && weeks > 1
        ? ' ($weeks semanas'
              '${pending.totalCup != null ? ' · ${pending.totalCup} CUP' : ''})'
        : '';
    final message =
        'Enviamos tu comprobante para el plan ${pending.planKey}$weeksNote.\n'
        'Esto puede tardar hasta 1-2 horas. Después de las 10 de la noche '
        'puede demorar más por el horario nocturno.\n'
        'Esta pantalla se actualiza sola en cuanto haya novedades.';

    return ListView(
      padding: const EdgeInsets.fromLTRB(24, 40, 24, 28),
      children: [
        const Center(
          child: SizedBox(
            width: 36,
            height: 36,
            child: CircularProgressIndicator(strokeWidth: 3),
          ),
        ),
        const SizedBox(height: 20),
        Text(
          'Revisando tu pago',
          textAlign: TextAlign.center,
          style: AppTextStyles.display(fontSize: 20, letterSpacing: 0.4),
        ),
        const SizedBox(height: 12),
        Text(
          message,
          textAlign: TextAlign.center,
          style: AppTextStyles.body(
            fontSize: 13,
            color: AppColors.textSecondary,
            height: 1.5,
          ),
        ),
        const SizedBox(height: 12),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(Icons.bolt, size: 14, color: AppColors.accent),
            const SizedBox(width: 4),
            Text(
              'Comprobando en vivo…',
              style: AppTextStyles.body(
                fontSize: 11.5,
                color: AppColors.accent,
              ),
            ),
          ],
        ),
        const SizedBox(height: 24),
        OutlinedButton(
          onPressed: onCancel,
          child: const Text('Cancelar solicitud'),
        ),
      ],
    );
  }
}

class _PaymentResultView extends StatelessWidget {
  const _PaymentResultView({
    required this.notification,
    required this.request,
    required this.usage,
    required this.onDone,
  });

  final NotificationItem? notification;
  final PendingPlanRequest request;
  final PlanUsage? usage;
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) {
    final approved = notification?.type == 'plan_approved';
    final denied = notification?.type == 'plan_denied';
    return ListView(
      padding: const EdgeInsets.fromLTRB(24, 48, 24, 28),
      children: [
        Icon(
          approved
              ? Icons.check_circle
              : denied
              ? Icons.cancel
              : Icons.info_outline,
          size: 56,
          color: approved
              ? AppColors.success
              : denied
              ? AppColors.danger
              : AppColors.textSecondary,
        ),
        const SizedBox(height: 16),
        Text(
          notification?.title ??
              (approved
                  ? '¡Pago aprobado!'
                  : denied
                  ? 'Pago no aprobado'
                  : 'Solicitud cerrada'),
          textAlign: TextAlign.center,
          style: AppTextStyles.display(fontSize: 22, letterSpacing: 0.4),
        ),
        const SizedBox(height: 10),
        Text(
          notification?.body ??
              (approved
                  ? 'Tu plan ${usage?.planName ?? request.planKey} ya está activo.'
                  : denied
                  ? 'No pudimos confirmar tu pago.'
                  : 'Consulta tus notificaciones para ver si hay novedades.'),
          textAlign: TextAlign.center,
          style: AppTextStyles.body(
            fontSize: 13,
            color: AppColors.textSecondary,
            height: 1.5,
          ),
        ),
        const SizedBox(height: 24),
        ElevatedButton(
          onPressed: onDone,
          child: Text(approved ? 'Continuar' : 'Volver a los planes'),
        ),
      ],
    );
  }
}

class _PlanCard extends StatelessWidget {
  const _PlanCard({
    required this.plan,
    required this.isCurrent,
    required this.enabled,
    required this.onPay,
  });

  final PlanInfo plan;
  final bool isCurrent;
  final bool enabled;
  final ValueChanged<PlanPaymentMethod> onPay;

  @override
  Widget build(BuildContext context) {
    final isFree = (plan.priceCup ?? 0) <= 0;
    final hasCardPrice = plan.hasCardOffer;
    final prices = [
      if (!isFree) '${_formatPrice(plan.priceCup)} CUP/sem',
      if (hasCardPrice) plan.cardOffer,
      if (isFree && !hasCardPrice) 'Gratis',
    ];

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.surfaceSecondary,
        borderRadius: BorderRadius.circular(AppRadii.lg),
        border: Border.all(
          color: isCurrent ? AppColors.accent : AppColors.border,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  plan.name ?? plan.key ?? '',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyles.display(
                    fontSize: 18,
                    letterSpacing: 0.3,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    for (final price in prices)
                      Text(
                        price,
                        textAlign: TextAlign.right,
                        style: AppTextStyles.body(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: isFree && !hasCardPrice
                              ? AppColors.textSecondary
                              : AppColors.accent,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
          if (isCurrent)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                'Tu plan actual',
                style: AppTextStyles.body(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: AppColors.accent,
                ),
              ),
            ),
          const SizedBox(height: 8),
          for (final feature in _featuresFor(plan))
            _PlanFeature(icon: feature.icon, label: feature.label),
          if (!isFree || hasCardPrice) const SizedBox(height: 12),
          if (!isFree)
            SizedBox(
              width: double.infinity,
              height: 43,
              child: ElevatedButton(
                onPressed: enabled
                    ? () => onPay(PlanPaymentMethod.transfermovil)
                    : null,
                child: const Text('Pagar en CUP'),
              ),
            ),
          if (hasCardPrice) ...[
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              height: 43,
              child: OutlinedButton(
                onPressed: enabled && plan.cardCheckoutUri != null
                    ? () => onPay(PlanPaymentMethod.tropipay)
                    : null,
                style: _secondaryButtonStyle,
                child: const Text('Pagar en USD'),
              ),
            ),
          ],
          if (!isFree && plan.key == 'ultra') ...[
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              height: 43,
              child: OutlinedButton(
                onPressed: enabled
                    ? () => onPay(PlanPaymentMethod.mobileBalance)
                    : null,
                style: _secondaryButtonStyle,
                child: const Text('Pagar con Saldo Móvil'),
              ),
            ),
          ],
        ],
      ),
    );
  }

  ButtonStyle get _secondaryButtonStyle {
    return OutlinedButton.styleFrom(
      backgroundColor: AppColors.surfaceSecondary,
      foregroundColor: AppColors.textPrimary,
      side: const BorderSide(color: AppColors.border),
    );
  }
}

class _PlanFeature extends StatelessWidget {
  const _PlanFeature({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3.5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1.5),
            child: Icon(icon, size: 13, color: AppColors.accent),
          ),
          const SizedBox(width: 7),
          Expanded(
            child: Text(
              label,
              style: AppTextStyles.body(
                fontSize: 12.5,
                color: AppColors.textSecondary,
                height: 1.4,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _PlanFeatureData {
  const _PlanFeatureData(this.icon, this.label);

  final IconData icon;
  final String label;
}

List<_PlanFeatureData> _featuresFor(PlanInfo plan) {
  return [
    _PlanFeatureData(
      Icons.movie_outlined,
      plan.downloadLimit == null
          ? 'Descargas ilimitadas'
          : '${plan.downloadLimit} '
                '${_plural(plan.downloadLimit!, 'descarga', 'descargas')} '
                'por periodo',
    ),
    _PlanFeatureData(
      Icons.movie_outlined,
      plan.streamLimit == null
          ? 'Reproducción online ilimitada'
          : plan.streamLimit == 0
          ? 'Sin reproducción online'
          : '${plan.streamLimit} '
                '${_plural(plan.streamLimit!, 'reproducción', 'reproducciones')} '
                'online',
    ),
    _PlanFeatureData(
      Icons.music_note,
      plan.musicStreamLimit == null
          ? 'Música ilimitada'
          : plan.musicStreamLimit == 0
          ? 'Sin reproducción de música'
          : '${plan.musicStreamLimit} '
                '${_plural(plan.musicStreamLimit!, 'reproducción', 'reproducciones')} '
                'de música',
    ),
    _PlanFeatureData(
      Icons.music_note,
      plan.musicDownloadLimit == null
          ? 'Descargas de música ilimitadas'
          : plan.musicDownloadLimit == 0
          ? 'Sin descargas de música'
          : '${plan.musicDownloadLimit} '
                '${_plural(plan.musicDownloadLimit!, 'descarga', 'descargas')} '
                'de música',
    ),
    if (plan.key == 'ultra') ...[
      const _PlanFeatureData(Icons.download_outlined, 'Descargas en lote'),
      const _PlanFeatureData(Icons.share_outlined, 'Sistema de referidos'),
    ],
  ];
}

String _plural(int value, String singular, String plural) {
  return value == 1 ? singular : plural;
}

String _formatPrice(double? value) {
  if (value == null) return '0';
  return value % 1 == 0 ? value.toStringAsFixed(0) : value.toStringAsFixed(2);
}

/// A renewal can be denied while the user's previous subscription stays active.
NotificationItem? findPlanDecision(
  List<NotificationItem> items,
  PendingPlanRequest request,
) {
  final requestedAt = _serverDate(request.createdAt);
  NotificationItem? latest;
  DateTime? latestAt;
  for (final item in items) {
    if (item.type != 'plan_approved' && item.type != 'plan_denied') continue;
    final issuedAt = _serverDate(item.createdAt);
    if (requestedAt != null &&
        issuedAt != null &&
        issuedAt.isBefore(requestedAt)) {
      continue;
    }
    final order = issuedAt != null && latestAt != null
        ? issuedAt.compareTo(latestAt)
        : 0;
    if (latest == null ||
        order > 0 ||
        (order == 0 && (item.id ?? 0) > (latest.id ?? 0))) {
      latest = item;
      latestAt = issuedAt;
    }
  }
  return latest;
}

DateTime? _serverDate(String? value) {
  final date = DateTime.tryParse(value ?? '');
  if (date == null || date.isUtc) return date;
  return DateTime.utc(
    date.year,
    date.month,
    date.day,
    date.hour,
    date.minute,
    date.second,
    date.millisecond,
    date.microsecond,
  );
}
