part of 'session_inspector_panel.dart';

class _AppliedConfigurationCard extends StatefulWidget {
  const _AppliedConfigurationCard({
    required this.runtime,
    required this.isWeb,
    required this.requestedContextSize,
  });

  final StudioRuntimeSnapshot runtime;
  final bool isWeb;
  final int? requestedContextSize;

  @override
  State<_AppliedConfigurationCard> createState() =>
      _AppliedConfigurationCardState();
}

class _AppliedConfigurationCardState extends State<_AppliedConfigurationCard> {
  bool _showAllAdjustments = false;

  @override
  Widget build(BuildContext context) {
    final palette = StudioPalette.of(context);
    final theme = Theme.of(context);
    final adjustmentColor = theme.brightness == Brightness.light
        ? Color.lerp(palette.amber, palette.textPrimary, 0.3)!
        : palette.amber;
    final runtime = widget.runtime;
    final report = runtime.loadReport;
    final contextSize = report?.contextSize ?? runtime.resolvedContextSize;
    final autoTunedFrom = runtime.autoTunedFromContextSize;
    final requestedContext =
        widget.requestedContextSize ?? runtime.resolvedContextSize;
    final runtimeCapped =
        contextSize != null &&
        requestedContext != null &&
        contextSize < requestedContext;
    final autoTuned =
        autoTunedFrom != null && autoTunedFrom != requestedContext;
    final gpuLayers = report?.gpuLayers ?? runtime.resolvedGpuLayers;
    final rows = <(String, String)>[
      (
        'Backend',
        StudioAndroidNpu.isNpuModel(runtime.activeDescriptor)
            ? 'LiteRT-LM'
            : report?.backendName ?? runtime.backendName,
      ),
      if (report != null) ...[
        ('Device', _deviceLabel(report, runtime.activeDescriptor)),
        ('Threads (decode / batch)', _threadsLabel(report)),
      ],
      if (contextSize != null)
        (
          'Context',
          [
            '$contextSize',
            if (runtimeCapped) 'Runtime cap from $requestedContext',
            if (autoTuned) 'Auto-Tune from $autoTunedFrom',
          ].join(' · '),
        ),
      if (gpuLayers != null) ('GPU layer target', '$gpuLayers'),
    ];
    final rowLines = [for (final (label, value) in rows) '$label: $value'];
    final adjustments = report?.adjustments.map(_adjustmentText).toList() ?? [];
    final visibleAdjustments = _showAllAdjustments
        ? adjustments
        : adjustments.take(1);
    final pending = report?.isProvisional == true
        ? 'Pending first generation'
        : null;
    final runtimeName = switch (report?.runtime ??
        runtime.capabilities?.runtime) {
      LlamaRuntime.llamaCpp => 'llama.cpp',
      LlamaRuntime.liteRtLm => 'LiteRT-LM',
      null => null,
    };
    final platform = widget.isWeb ? 'Web' : theme.platform.name;
    const title = 'Applied configuration';
    final summary = [?pending, ...rowLines, ...visibleAdjustments].join('\n');
    final copyText = [
      title,
      if (runtimeName != null) 'Runtime: $runtimeName',
      'Platform: $platform',
      ...rowLines,
      ?pending,
      for (final adjustment in adjustments) '- $adjustment',
    ].join('\n');

    return Semantics(
      container: true,
      explicitChildNodes: true,
      label: '$title: $summary',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: ExcludeSemantics(
                  child: Text(
                    title,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: palette.textPrimary,
                    ),
                  ),
                ),
              ),
              IconButton(
                tooltip: 'Copy configuration',
                visualDensity: VisualDensity.compact,
                icon: Icon(
                  Icons.copy_rounded,
                  size: 16,
                  color: palette.textSecondary,
                ),
                onPressed: () =>
                    Clipboard.setData(ClipboardData(text: copyText)),
              ),
            ],
          ),
          ExcludeSemantics(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (pending != null)
                  Text(
                    pending,
                    style: TextStyle(fontSize: 12, color: adjustmentColor),
                  ),
                for (final (label, value) in rows)
                  Padding(
                    padding: const EdgeInsets.only(top: 5),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          label,
                          style: TextStyle(
                            fontSize: 11,
                            color: palette.textSecondary,
                          ),
                        ),
                        Text(
                          value,
                          style: TextStyle(
                            fontSize: 12,
                            color: palette.textPrimary,
                          ),
                        ),
                      ],
                    ),
                  ),
                for (final adjustment in visibleAdjustments)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      adjustment,
                      style: TextStyle(fontSize: 12, color: adjustmentColor),
                    ),
                  ),
              ],
            ),
          ),
          if (adjustments.length > 1)
            TextButton(
              onPressed: () =>
                  setState(() => _showAllAdjustments = !_showAllAdjustments),
              child: Text(
                _showAllAdjustments
                    ? 'Show less'
                    : '+${adjustments.length - 1} more',
              ),
            ),
        ],
      ),
    );
  }

  static String _deviceLabel(
    LlamaLoadReport report,
    StudioModelDescriptor? descriptor,
  ) {
    if (report.runtime == LlamaRuntime.liteRtLm &&
        report.requestedDevice == ComputeDevice.npu) {
      return _npuDeviceLabel(
        report.liteRtLmNpuPlacement,
        StudioAndroidNpu.isMediaTekModel(descriptor) ? 'NPU' : 'TPU',
      );
    }
    if (report.runtime == LlamaRuntime.llamaCpp &&
        report.device == ComputeDevice.npu) {
      return 'NPU · ${report.backendName}';
    }
    String displayName(ComputeDevice device) =>
        device == ComputeDevice.auto ? 'Auto' : device.name.toUpperCase();
    final applied = displayName(report.device);
    return report.device == report.requestedDevice
        ? applied
        : '${displayName(report.requestedDevice)} → $applied';
  }

  static String _threadsLabel(LlamaLoadReport report) {
    const runtimeDefault = 'runtime default';
    final decode = report.threads?.toString();
    final batch = report.threadsBatch?.toString();
    if (decode == null && batch == null) return runtimeDefault;
    return '${decode ?? runtimeDefault} / ${batch ?? runtimeDefault}';
  }

  static String _adjustmentText(LlamaLoadAdjustment adjustment) {
    final headline = switch (adjustment.kind) {
      LlamaLoadAdjustmentKind.platformDefaultCpu =>
        'This platform defaults to CPU',
      LlamaLoadAdjustmentKind.gpuBackendUnavailable =>
        'GPU backend unavailable',
      LlamaLoadAdjustmentKind.gpuDeviceRefused => 'GPU device refused',
      LlamaLoadAdjustmentKind.gpuDeviceExcluded => 'GPU device excluded',
      LlamaLoadAdjustmentKind.gpuMemoryFit =>
        'GPU memory fit adjusted the load',
      LlamaLoadAdjustmentKind.gpuEngineFallback =>
        'GPU initialization fell back to CPU',
      LlamaLoadAdjustmentKind.devicePlacementUnverified =>
        'NPU placement is not confirmed',
      LlamaLoadAdjustmentKind.npuMetadataMissing =>
        'NPU model lacks executor metadata',
    };
    return '$headline. ${adjustment.message}';
  }
}

String _npuDeviceLabel(
  LiteRtLmNpuPlacementReport? placement,
  String accelerator,
) {
  final observed = switch (placement) {
    LiteRtLmNpuPlacementReport(turn: LiteRtLmNpuTurnPlacement.participated) =>
      '$accelerator participated (CPU partition coverage unknown)',
    LiteRtLmNpuPlacementReport(turn: LiteRtLmNpuTurnPlacement.cpuFallback) =>
      '$accelerator execution refused (CPU fallback)',
    LiteRtLmNpuPlacementReport(
      engine: LiteRtLmNpuEnginePlacement.resolvedElsewhere,
    ) ||
    LiteRtLmNpuPlacementReport(
      compatibility: LiteRtLmNpuCompatibility.unavailable ||
          LiteRtLmNpuCompatibility.incompatible ||
          LiteRtLmNpuCompatibility.unsupportedProtocol,
    ) => '$accelerator placement refused',
    LiteRtLmNpuPlacementReport(
      engine: LiteRtLmNpuEnginePlacement.admitted,
      turn: LiteRtLmNpuTurnPlacement.none || LiteRtLmNpuTurnPlacement.pending,
    ) =>
      'Awaiting a verified $accelerator turn',
    _ => '$accelerator execution unverified',
  };
  return 'NPU requested · $observed';
}
