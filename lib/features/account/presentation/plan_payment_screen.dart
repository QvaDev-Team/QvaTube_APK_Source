import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/platform/device_channel.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_text.dart';
import '../../catalog/application/catalog_providers.dart';
import '../../catalog/domain/catalog_models.dart';

/// Forma de pago de un plan.
enum PlanPaymentMethod { transfermovil, tropipay, mobileBalance }

typedef PlanPaymentOutcome = ({PendingPlanRequest? request, String? conflict});

/// Precio fijo del plan Ultra pagado con Saldo Móvil (1 mes), igual que la web.
const int mobileBalancePriceCup = 120;

/// Total en CUP con el descuento por semanas (espejo de
/// `services/plans.py:compute_cup_total`; solo para mostrarlo: el backend
/// recalcula el monto real al crear la solicitud).
({int total, bool discounted}) computeCupTotal({
  required double pricePerWeek,
  required int weeks,
  required int discountMinWeeks,
  required double discountRate,
}) {
  final subtotal = pricePerWeek * weeks;
  final discounted = weeks >= discountMinWeeks;
  return (
    total: (discounted ? subtotal * (1 - discountRate) : subtotal).round(),
    discounted: discounted,
  );
}

/// QR de Transfermóvil para pagar (TRANSFERMOVIL_ETECSA,TRANSFERENCIA,
/// tarjeta, teléfono). Solo se muestra si la tarjeta configurada en el
/// servidor es la misma que lleva el QR: si cambia, no sale un QR viejo.
const String _transfermovilQrAsset = 'assets/pagos/qr-transfermovil.png';
const String _transfermovilQrCard = '9238129977296526';

bool _qrMatchesCard(String? card) =>
    card != null && card.replaceAll(RegExp(r'\D'), '') == _transfermovilQrCard;

/// Pago por Transfermóvil, Saldo Móvil o tarjeta con TropiPay.
///
/// La captura se sube en cuanto se elige (`POST /api/plans/upload-proof`) para
/// que "Enviar comprobante" solo confirme con el token y se sienta inmediato
/// aunque la conexión sea lenta, igual que la web.
class PlanPaymentScreen extends ConsumerStatefulWidget {
  const PlanPaymentScreen({
    super.key,
    required this.plan,
    required this.method,
  });

  final PlanInfo plan;
  final PlanPaymentMethod method;

  @override
  ConsumerState<PlanPaymentScreen> createState() => _PlanPaymentScreenState();
}

enum _UploadState { idle, uploading, ready, error }

class _PlanPaymentScreenState extends ConsumerState<PlanPaymentScreen> {
  static const int _maxPhotoBytes = 8 * 1024 * 1024;

  final _payerController = TextEditingController();
  late int _weeks = widget.plan.cupMinWeeks ?? 1;
  String? _photoPath;
  String? _uploadToken;
  Future<void>? _uploadFuture;
  _UploadState _uploadState = _UploadState.idle;
  bool _submitting = false;
  bool _pickingPhoto = false;
  bool _showReceiptForm = false;
  String? _error;

  bool get _isMobileBalance => widget.method == PlanPaymentMethod.mobileBalance;
  bool get _isCard => widget.method == PlanPaymentMethod.tropipay;
  int get _minWeeks => widget.plan.cupMinWeeks ?? 1;
  int get _maxWeeks => widget.plan.cupMaxWeeks ?? 52;
  int get _discountMinWeeks => widget.plan.cupDiscountMinWeeks ?? 4;
  double get _discountRate => widget.plan.cupDiscountRate ?? 0.10;

  @override
  void dispose() {
    _payerController.dispose();
    super.dispose();
  }

  void _setWeeks(int value) {
    setState(() => _weeks = value.clamp(_minWeeks, _maxWeeks));
  }

  Future<void> _pickPhoto() async {
    if (_pickingPhoto || _submitting) return;
    setState(() => _pickingPhoto = true);
    try {
      final path = await DeviceChannel.pickImage();
      if (!mounted || path == null || path.isEmpty) return;
      final bytes = await File(path).length();
      if (!mounted) return;
      if (bytes > _maxPhotoBytes) {
        setState(() => _error = 'La imagen no puede superar los 8 MB.');
        return;
      }
      setState(() {
        _photoPath = path;
        _uploadToken = null;
        _uploadState = _UploadState.uploading;
        _error = null;
      });
      _uploadFuture = _upload(path);
    } catch (_) {
      if (mounted) setState(() => _error = 'No se pudo leer la captura.');
    } finally {
      if (mounted) setState(() => _pickingPhoto = false);
    }
  }

  Future<void> _upload(String path) async {
    try {
      final token = await ref
          .read(catalogApiProvider)
          .uploadPlanProof(path, requireHttps: _isCard);
      if (!mounted || _photoPath != path) return;
      setState(() {
        _uploadToken = token;
        _uploadState = _UploadState.ready;
      });
    } catch (_) {
      if (!mounted || _photoPath != path) return;
      setState(() => _uploadState = _UploadState.error);
    }
  }

  Future<void> _submit() async {
    if (_submitting || _pickingPhoto) return;
    final photo = _photoPath;
    final payer = _payerController.text.trim();

    if (_isCard && (payer.runes.length < 3 || payer.runes.length > 80)) {
      setState(
        () => _error = 'Escribe un nombre o correo de 3 a 80 caracteres.',
      );
      return;
    }

    if (_isMobileBalance) {
      final destination = _destinationPhone;
      if (destination.isEmpty) {
        setState(
          () => _error = 'Este método de pago todavía no está configurado. Contacta con soporte.',
        );
        return;
      }
      final digits = payer.replaceAll(RegExp(r'\D'), '');
      if (!RegExp(r'^[+]?[-()\s\d]{7,20}$').hasMatch(payer) ||
          digits.length < 7) {
        setState(
          () => _error = 'Introduce el número de teléfono del comprobante.',
        );
        return;
      }
    }
    if (photo == null) {
      setState(() => _error = 'Adjunta la captura del comprobante primero.');
      return;
    }

    setState(() {
      _submitting = true;
      _error = null;
    });
    final api = ref.read(catalogApiProvider);
    int? requestId;
    final now = DateTime.now();
    final submittedAt = DateTime.fromMillisecondsSinceEpoch(
      now.millisecondsSinceEpoch ~/ 1000 * 1000,
      isUtc: true,
    ).toIso8601String();
    try {
      if (_uploadState == _UploadState.uploading) await _uploadFuture;
      if (!mounted) return;
      if (_isCard) {
        final token =
            _uploadToken ??
            await api.uploadPlanProof(photo, requireHttps: true);
        requestId = await api.subscribeTropipay(
          uploadToken: token,
          payer: payer,
        );
      } else if (_isMobileBalance) {
        final token = _uploadToken ?? await api.uploadPlanProof(photo);
        await api.subscribeMobileBalance(
          uploadToken: token,
          senderPhone: payer,
        );
      } else {
        // Sin token (falló la pre-subida) se manda la foto en el mismo POST.
        await api.subscribePlan(
          planKey: widget.plan.key!,
          weeks: _weeks,
          uploadToken: _uploadToken,
          photoPath: _uploadToken == null ? photo : null,
        );
      }
      if (!mounted) return;
      Navigator.of(context).pop<PlanPaymentOutcome>((
        request: PendingPlanRequest(
          id: requestId,
          planKey: widget.plan.key!,
          method: switch (widget.method) {
            PlanPaymentMethod.transfermovil => 'transfermovil',
            PlanPaymentMethod.tropipay => 'tropipay',
            PlanPaymentMethod.mobileBalance => 'mobile_balance',
          },
          createdAt: submittedAt,
          weeks: _isCard || _isMobileBalance ? null : _weeks,
        ),
        conflict: null,
      ));
    } on ApiException catch (error) {
      if (!mounted) return;
      if (error.statusCode == 409) {
        Navigator.of(context)
            .pop<PlanPaymentOutcome>((request: null, conflict: error.message));
        return;
      }
      setState(() {
        _submitting = false;
        _error = error.message;
        if (error.statusCode == 410) {
          _uploadToken = null;
          _uploadState = _UploadState.error;
        }
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = 'No se pudo enviar el comprobante.';
      });
    }
  }

  String get _destinationPhone =>
      ref.read(siteConfigProvider).value?.mobileBalancePhone?.trim() ?? '';

  @override
  Widget build(BuildContext context) {
    if (_isCard && !_showReceiptForm) return _buildCardCheckout(context);
    return PopScope(canPop: !_submitting, child: _buildReceiptForm(context));
  }

  Widget _buildCardCheckout(BuildContext context) {
    final uri = widget.plan.cardCheckoutUri;
    return Scaffold(
      appBar: AppBar(title: const Text('Pagar QvaTube Ultra')),
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) => ListView(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
            children: [
              _InfoBox(
                children: [Text('${widget.plan.cardOffer} con tarjeta.')],
              ),
              const SizedBox(height: 14),
              if (uri != null && Platform.isAndroid)
                SizedBox(
                  height: (constraints.maxHeight - 230).clamp(200.0, 900.0),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(AppRadii.lg),
                    child: AndroidView(
                      viewType: 'qvatube/card-checkout',
                      creationParams: {'url': uri.toString()},
                      creationParamsCodec: const StandardMessageCodec(),
                      gestureRecognizers: {
                        Factory<EagerGestureRecognizer>(
                          EagerGestureRecognizer.new,
                        ),
                      },
                    ),
                  ),
                ),
              if (uri != null)
                TextButton.icon(
                  icon: const Icon(Icons.open_in_new),
                  label: const Text('Abrir en el navegador'),
                  onPressed: () async {
                    final opened = await DeviceChannel.openCardCheckout(uri);
                    if (!opened && context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('No se pudo abrir el navegador.'),
                        ),
                      );
                    }
                  },
                ),
              ElevatedButton(
                onPressed: () => setState(() => _showReceiptForm = true),
                child: const Text('Ya pagué, enviar comprobante'),
              ),
              const SizedBox(height: 8),
              OutlinedButton(
                onPressed: () => Navigator.of(context).maybePop(),
                child: const Text('Volver'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildReceiptForm(BuildContext context) {
    final config = ref.watch(siteConfigProvider).value;
    final plan = widget.plan;
    final cup = computeCupTotal(
      pricePerWeek: plan.priceCup ?? 0,
      weeks: _weeks,
      discountMinWeeks: _discountMinWeeks,
      discountRate: _discountRate,
    );

    return Scaffold(
      backgroundColor: AppColors.surface,
      appBar: AppBar(
        leading: IconButton(
          onPressed: () => Navigator.of(context).maybePop(),
          icon: const Icon(Icons.arrow_back),
        ),
        title: Text(
          _isCard || _isMobileBalance
              ? 'Pagar QvaTube Ultra'
              : 'Pagar ${plan.name ?? ''}',
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 28),
        children: [
          if (_isCard) ...[
            _InfoBox(children: [Text('Pago con tarjeta · ${plan.cardOffer}.')]),
            const SizedBox(height: 10),
            const _Warning(
              text:
                  'Escribe el nombre o correo que usaste al pagar. Lo usamos '
                  'para ubicar el pago y activar tu plan.',
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _payerController,
              enabled: !_submitting,
              maxLength: 80,
              textInputAction: TextInputAction.done,
              decoration: const InputDecoration(
                labelText: 'Nombre o correo del pago',
                counterText: '',
              ),
            ),
          ] else ...[
            if (!_isMobileBalance) ...[
              _WeeksPicker(
                weeks: _weeks,
                onChanged: _setWeeks,
                discountMinWeeks: _discountMinWeeks,
                discountPct: (_discountRate * 100).round(),
              ),
              const SizedBox(height: 14),
            ],
            _InfoBox(
              trailing: !_isMobileBalance && _qrMatchesCard(config?.paymentCard)
                  ? const _TransfermovilQr()
                  : null,
              children: _isMobileBalance
                  ? [
                      Text.rich(
                        TextSpan(
                          text: 'Transfiere ',
                          children: [
                            _bold('$mobileBalancePriceCup CUP'),
                            const TextSpan(
                              text: ' de saldo móvil por 1 mes a:',
                            ),
                          ],
                        ),
                      ),
                      _CopyRow(
                        label: 'Número a recargar',
                        value: config?.mobileBalancePhone ?? '',
                      ),
                    ]
                  : [
                      Text.rich(
                        TextSpan(
                          text: 'Transfiere ',
                          children: [
                            _bold('${cup.total} CUP'),
                            const TextSpan(text: ' por Transfermóvil a:'),
                          ],
                        ),
                      ),
                      _CopyRow(
                        label: 'Tarjeta',
                        value: config?.paymentCard ?? '',
                      ),
                      _CopyRow(
                        label: 'Número de confirmación',
                        value: config?.paymentPhone ?? '',
                      ),
                      Text.rich(
                        TextSpan(
                          text: 'A nombre de: ',
                          children: [_bold(config?.paymentName ?? 'QvaTube')],
                        ),
                      ),
                    ],
            ),
            const SizedBox(height: 10),
            _Warning(
              text: _isMobileBalance
                  ? 'Escribe abajo el número de teléfono del comprobante: lo '
                        'usamos para ubicar tu recarga y activar tu plan.'
                  : 'Usa ese número de confirmación para el pago: es la única '
                        'forma que tenemos de contactarte si hay algún problema.',
            ),
            if (!_isMobileBalance && _weeks > 1) ...[
              const SizedBox(height: 8),
              Text(
                cup.discounted
                    ? 'Son $_weeks semanas — ${cup.total} CUP en vez de '
                          '${((plan.priceCup ?? 0) * _weeks).round()} CUP '
                          '(${(_discountRate * 100).round()}% off aplicado).'
                    : 'Son $_weeks semanas de '
                          '${(plan.priceCup ?? 0).round()} CUP cada una.',
                style: AppTextStyles.body(
                  fontSize: 12,
                  color: cup.discounted
                      ? AppColors.success
                      : AppColors.textSecondary,
                ),
              ),
            ],
            if (_isMobileBalance) ...[
              const SizedBox(height: 14),
              TextField(
                controller: _payerController,
                keyboardType: TextInputType.phone,
                maxLength: 20,
                decoration: const InputDecoration(
                  counterText: '',
                  labelText: 'Número de teléfono del comprobante',
                  hintText: 'Número desde el que recargaste',
                ),
              ),
            ],
          ],
          const SizedBox(height: 14),
          _PhotoPicker(
            path: _photoPath,
            state: _uploadState,
            onTap:
                _submitting ||
                    _pickingPhoto ||
                    _uploadState == _UploadState.uploading
                ? null
                : _pickPhoto,
          ),
          if (_error != null) ...[
            const SizedBox(height: 10),
            Text(
              _error!,
              style: AppTextStyles.body(
                fontSize: 12.5,
                color: AppColors.danger,
              ),
            ),
          ],
          const SizedBox(height: 16),
          SizedBox(
            height: 46,
            child: ElevatedButton(
              onPressed: _submitting || _pickingPhoto ? null : _submit,
              child: Text(_submitting ? 'Enviando…' : 'Enviar comprobante'),
            ),
          ),
          const SizedBox(height: 10),
          SizedBox(
            height: 46,
            child: OutlinedButton(
              onPressed: _submitting
                  ? null
                  : () => Navigator.of(context).maybePop(),
              child: const Text('Volver'),
            ),
          ),
        ],
      ),
    );
  }

  static TextSpan _bold(String text) => TextSpan(
    text: text,
    style: const TextStyle(fontWeight: FontWeight.w800),
  );
}

class _WeeksPicker extends StatelessWidget {
  const _WeeksPicker({
    required this.weeks,
    required this.onChanged,
    required this.discountMinWeeks,
    required this.discountPct,
  });

  final int weeks;
  final ValueChanged<int> onChanged;
  final int discountMinWeeks;
  final int discountPct;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '¿Cuántas semanas quieres pagar?',
          style: AppTextStyles.body(fontSize: 13, fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            IconButton.filledTonal(
              onPressed: () => onChanged(weeks - 1),
              icon: const Icon(Icons.remove),
            ),
            Expanded(
              child: Text(
                '$weeks ${weeks == 1 ? 'semana' : 'semanas'}',
                textAlign: TextAlign.center,
                style: AppTextStyles.display(fontSize: 20),
              ),
            ),
            IconButton.filledTonal(
              onPressed: () => onChanged(weeks + 1),
              icon: const Icon(Icons.add),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            const Icon(Icons.bolt, size: 14, color: AppColors.accent),
            const SizedBox(width: 4),
            Expanded(
              child: Text(
                'Paga $discountMinWeeks+ semanas juntas y llévate '
                '$discountPct% de descuento.',
                style: AppTextStyles.body(
                  fontSize: 11.5,
                  color: AppColors.textSecondary,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _InfoBox extends StatelessWidget {
  const _InfoBox({required this.children, this.trailing});

  final List<Widget> children;

  /// Se pone a la derecha del texto (el QR de Transfermóvil).
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.surfaceSecondary,
        borderRadius: BorderRadius.circular(AppRadii.md),
        border: Border.all(color: AppColors.border),
      ),
      child: DefaultTextStyle.merge(
        style: AppTextStyles.body(fontSize: 13, height: 1.6),
        child: trailing == null
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: children,
              )
            : Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: children,
                    ),
                  ),
                  const SizedBox(width: 12),
                  trailing!,
                ],
              ),
      ),
    );
  }
}

/// QR de Transfermóvil junto al monto; al tocarlo se amplía para escanearlo
/// desde otro teléfono.
class _TransfermovilQr extends StatelessWidget {
  const _TransfermovilQr();

  static const double _size = 104;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: 'QR de Transfermóvil. Toca para ampliarlo',
      child: GestureDetector(
        onTap: () => _showLarge(context),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: _size,
              height: _size,
              padding: const EdgeInsets.all(4),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(AppRadii.sm),
                boxShadow: [
                  BoxShadow(
                    color: AppColors.accent.withValues(alpha: 0.35),
                    blurRadius: 14,
                  ),
                ],
              ),
              child: Image.asset(
                _transfermovilQrAsset,
                fit: BoxFit.contain,
                filterQuality: FilterQuality.none,
              ),
            ),
            const SizedBox(height: 6),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.zoom_in, size: 13, color: AppColors.accent),
                const SizedBox(width: 3),
                Text(
                  'Ampliar',
                  style: AppTextStyles.body(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: AppColors.accent,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  void _showLarge(BuildContext context) {
    showDialog<void>(
      context: context,
      builder: (context) => Dialog(
        backgroundColor: AppColors.surface,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Escanéalo con Transfermóvil',
                style: AppTextStyles.body(
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 14),
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(AppRadii.md),
                ),
                child: Image.asset(
                  _transfermovilQrAsset,
                  width: 260,
                  height: 260,
                  filterQuality: FilterQuality.none,
                ),
              ),
              const SizedBox(height: 10),
              Text(
                'El monto lo escribes tú en Transfermóvil.',
                textAlign: TextAlign.center,
                style: AppTextStyles.body(
                  fontSize: 12,
                  color: AppColors.textSecondary,
                ),
              ),
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('Cerrar'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Etiqueta en su línea y, debajo, el valor en una sola línea (se encoge un
/// poco si no cabe, nunca se parte: así la tarjeta se lee y se copia bien)
/// con el botón de copiar al lado.
class _CopyRow extends StatelessWidget {
  const _CopyRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final configured = value.trim().isNotEmpty;
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '$label:',
            style: AppTextStyles.body(
              fontSize: 12,
              height: 1.3,
              color: AppColors.textSecondary,
            ),
          ),
          Row(
            children: [
              Flexible(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    configured ? value : 'No configurado',
                    maxLines: 1,
                    softWrap: false,
                    style: AppTextStyles.body(
                      fontSize: 14,
                      height: 1.4,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
              ),
              if (configured)
                IconButton(
                  tooltip: 'Copiar $label',
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: value));
                    if (!context.mounted) return;
                    ScaffoldMessenger.of(context)
                      ..hideCurrentSnackBar()
                      ..showSnackBar(
                        SnackBar(content: Text('$label copiado.')),
                      );
                  },
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints.tightFor(
                    width: 34,
                    height: 30,
                  ),
                  color: AppColors.accent,
                  icon: const Icon(Icons.copy, size: 16),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _Warning extends StatelessWidget {
  const _Warning({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Padding(
          padding: EdgeInsets.only(top: 2),
          child: Icon(Icons.flag_outlined, size: 14, color: AppColors.danger),
        ),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            text,
            style: AppTextStyles.body(
              fontSize: 12,
              color: AppColors.danger,
              height: 1.4,
            ),
          ),
        ),
      ],
    );
  }
}

class _PhotoPicker extends StatelessWidget {
  const _PhotoPicker({
    required this.path,
    required this.state,
    required this.onTap,
  });

  final String? path;
  final _UploadState state;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final (IconData? icon, String status, Color color) = switch (state) {
      _UploadState.uploading => (
        null,
        'Subiendo captura…',
        AppColors.textMuted,
      ),
      _UploadState.ready => (
        Icons.check,
        'Lista para enviar',
        AppColors.success,
      ),
      _UploadState.error => (
        Icons.refresh,
        'Se enviará al tocar "Enviar comprobante"',
        AppColors.textSecondary,
      ),
      _UploadState.idle => (null, '', AppColors.textMuted),
    };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(AppRadii.md),
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: AppColors.surfaceSecondary,
              borderRadius: BorderRadius.circular(AppRadii.md),
              border: Border.all(
                color: path == null ? AppColors.border : AppColors.accent,
              ),
            ),
            child: path == null
                ? Column(
                    children: [
                      const Icon(
                        Icons.add_photo_alternate_outlined,
                        color: AppColors.textMuted,
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'Toca para adjuntar la captura del pago',
                        style: AppTextStyles.body(
                          fontSize: 12.5,
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ],
                  )
                : Row(
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(6),
                        child: Image.file(
                          File(path!),
                          width: 56,
                          height: 56,
                          fit: BoxFit.cover,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          '${path!.split('/').last}\nToca para cambiarla',
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: AppTextStyles.body(
                            fontSize: 12,
                            color: AppColors.textSecondary,
                          ),
                        ),
                      ),
                    ],
                  ),
          ),
        ),
        if (status.isNotEmpty) ...[
          const SizedBox(height: 6),
          Row(
            children: [
              if (icon == null)
                const SizedBox(
                  width: 12,
                  height: 12,
                  child: CircularProgressIndicator(strokeWidth: 1.5),
                )
              else
                Icon(icon, size: 14, color: color),
              const SizedBox(width: 6),
              Text(
                status,
                style: AppTextStyles.body(fontSize: 11.5, color: color),
              ),
            ],
          ),
        ],
      ],
    );
  }
}
