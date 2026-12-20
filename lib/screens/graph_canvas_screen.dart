import '../widgets/canvas_zoom_control.dart';
import '../widgets/unsaved_graph_guard.dart';
import '../widgets/moisture_reading_dialog.dart';
import '../widgets/expandable_action_card.dart';
import 'dart:async';
import 'dart:ui' as ui;
import '../services/locked_graph_watermark.dart';
import '../services/callout_geometry.dart';
import '../services/graph_pdf_raster.dart';
import '../services/curve_measurements.dart';
import 'dart:math' as math;
import 'dart:convert';

import 'package:flex_color_picker/flex_color_picker.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/scheduler.dart';
import 'package:http/http.dart' show ClientException;
import 'package:package_info_plus/package_info_plus.dart';

import '../editor/editor_interaction_controller.dart';
import '../editor/drawing_scale.dart';
import '../editor/rectangle_geometry.dart';
import '../editor/label_presentation.dart';
import '../models/graph_annotation.dart';
import '../models/marker_color_palette.dart';
import '../models/graph_document.dart';
import '../models/graph_marker_catalog.dart';
import '../models/freehand_stroke.dart';
import '../models/graph_point.dart';
import '../models/graph_shape.dart';
import '../models/job.dart';
import '../models/trace_geometry.dart';
import '../models/wall_segment.dart';
import 'trace_workspace_screen.dart';
import '../services/graph_file_handoff_factory.dart';
import '../services/graph_file_handoff.dart';
import '../services/cloud_drafts/graph_draft_workspace.dart';
import '../services/cloud_drafts/graph_draft_editor_repository.dart';
import 'cloud_drafts/graph_draft_editor_screen.dart';
import '../widgets/cloud_drafts/graph_draft_sync_panel.dart';
import '../models/cloud_graph_draft.dart';
import 'new_job_screen.dart';
import '../widgets/graph_file_handoff_dialog.dart';
import '../services/export_bounds_calculator.dart';
import '../services/bugman_portal_service_factory.dart';
import '../services/bugman_portal_service.dart';
import '../services/portal_sign_in.dart';
import '../services/graph_export_legend.dart';
import '../services/graph_image_export.dart';
import '../services/measurement_format.dart';
import '../services/measurement_service.dart';
import '../services/editor_viewport.dart';
import '../widgets/shape_classification_dialog.dart';
import '../services/structure_join.dart';
import '../services/graph_pdf_export.dart';
import '../services/graph_pdf_photos.dart';
import '../services/graph_photo_optimizer_factory.dart';
import '../services/graph_photo_service.dart';
import '../services/graph_photo_picker_factory.dart';
import '../services/graph_repository.dart';
import '../services/graph_repository_stub.dart';
import '../services/marker_defaults_store.dart';
import '../services/marker_defaults_store_factory.dart';
import '../services/sales_brain_bridge.dart';
import '../services/sales_brain_navigation.dart';
import '../services/trace_projection_service.dart';
import '../services/trace_imagery_service.dart';
import '../services/trace_area_service.dart';
import '../services/trace_workspace_defaults.dart';
import '../services/address_suggestion_service.dart';
import '../widgets/canvas_toolbar.dart';
import '../widgets/graph_title.dart';
import '../widgets/freehand_strokes_painter.dart';
import '../widgets/graph_annotations_painter.dart';
import '../widgets/graph_grid_painter.dart';
import '../widgets/graph_shapes_painter.dart';
import '../widgets/wall_segments_painter.dart';
import '../widgets/trace_geometry_painter.dart';
import '../widgets/graph_scene_boundary.dart';
import '../services/trace_presentation.dart';

class GraphCanvasScreen extends StatefulWidget {
  const GraphCanvasScreen({
    this.verifiedFinalization,
    this.job,
    this.document,
    this.repository,
    this.photoPicker,
    this.portalService,
    this.onPortalSignIn,
    this.portalKey,
    this.markerDefaultsStore,
    this.fileHandoff,
    this.cloudDraftSession,
    this.onCreateAccountGraph,
    this.presentationMode = false,
    this.completePackagePreview = false,
    this.presentationFitToContent = false,
    this.fitToContentOnOpen = false,
    this.traceAddressService,
    this.traceAddressAttribution,
    this.presentationMarkerIds = const <String>{},
    super.key,
  }) : assert(job != null || document != null);

  static const String routeName = '/graph-canvas';

  final PortalGraphFinalization? verifiedFinalization;
  final Job? job;
  final GraphDocument? document;
  final GraphRepository? repository;
  final GraphPhotoPicker? photoPicker;
  final BugManPortalService? portalService;
  final ValueChanged<String>? onPortalSignIn;
  final String? portalKey;
  final MarkerDefaultsStore? markerDefaultsStore;
  final GraphFileHandoff? fileHandoff;
  final GraphDraftEditorSession? cloudDraftSession;
  final Future<void> Function(GraphDocument, Map<String, Uint8List>)?
      onCreateAccountGraph;
  final bool presentationMode;
  final bool completePackagePreview;
  final bool presentationFitToContent;

  /// Transient screen framing for explicitly opened local graphs and copies.
  final bool fitToContentOnOpen;
  final AddressSuggestionService? traceAddressService;
  final Widget? traceAddressAttribution;
  final Set<String> presentationMarkerIds;

  @override
  State<GraphCanvasScreen> createState() => _GraphCanvasScreenState();
}

class _GraphCanvasScreenState extends State<GraphCanvasScreen> {
  static const Size _canvasSize = Size(3600, 2600);
  Rect get _sceneBounds {
    var bounds = (Offset.zero & _canvasSize).expandToInclude(
      ExportBoundsCalculator.forDocument(_document),
    );
    for (final annotation in _annotations) {
      if (GraphAnnotationsPainter.isCallout(annotation)) {
        bounds = bounds.expandToInclude(
          GraphAnnotationsPainter.calloutBounds(annotation, _labels),
        );
        bounds = bounds.expandToInclude(
          Rect.fromCircle(
            center: Offset(
              (annotation.extraProperties['calloutTipX'] as num).toDouble(),
              (annotation.extraProperties['calloutTipY'] as num).toDouble(),
            ),
            radius: 16 / _labels.zoom,
          ),
        );
      }
    }
    return bounds;
  }

  static const double _endpointSnapDistance = 22;
  double get _gridSnapSize => _drawingScale.canonicalGridSpacing;
  DrawingScale _drawingScale = const DrawingScale();
  double _labelTextScale = 1;
  LabelPresentation get _labels => LabelPresentation(
        zoom: math.sqrt(
              math.pow(_transformationController.value.entry(0, 0), 2) +
                  math.pow(_transformationController.value.entry(1, 0), 2),
            ) *
            _drawingScale.presentationFactor,
        textScale: _labelTextScale,
        bounded: true,
      );
  void _viewportChanged() {
    if (mounted) setState(() {});
  }

  Offset _scenePoint(Offset viewportPoint) => _drawingScale.toCanonical(
        _transformationController.toScene(viewportPoint),
      );
  static const double _minimumWallLength = 6;
  static const double _tapMovementLimit = 10;
  static const Duration _doubleClickWindow = Duration(milliseconds: 360);
  static const double _angleSnapToleranceRadians = math.pi / 18;
  double get _objectHitDistance => 22 / _labels.zoom;
  double get _handleHitDistance => 22 / _labels.zoom;
  double get _traceDisplayScale =>
      TraceGeometryPainter.displayScaleFor(_traces, _labels);

  final FocusNode _editorFocusNode = FocusNode(debugLabel: 'Graph editor');
  bool _multiTouchPanning = false;
  final GlobalKey _canvasBoundaryKey = GlobalKey(debugLabel: 'Graph export');
  final GlobalKey _presentationBoundaryKey = GlobalKey(
    debugLabel: 'Customer graph export',
  );
  void Function()? _stopPresentationExport;
  final GlobalKey _canvasViewportKey = GlobalKey(debugLabel: 'Graph viewport');
  final TransformationController _transformationController =
      TransformationController();
  Matrix4? _fittedViewport;
  // Not `late final`: "Save As New" recovery (items 10/11 of the
  // production pass) needs to swap in a fresh GraphDocument (via
  // GraphDocument.withNewIdentity) mid-session without tearing down and
  // rebuilding the whole editor. See _replaceDocumentWithNewIdentity().
  late GraphDocument _document;
  late final GraphRepository _repository;
  late final BugManPortalService _portalService;
  String? _portalKey;
  late final GraphPhotoPicker _photoPicker;
  final Map<String, Uint8List> _pendingPhotoBlobs = {};
  final Set<String> _deletedPhotoBlobKeys = {};
  late final EditorInteractionController _interaction;
  final List<_UndoEntry> _undoStack = <_UndoEntry>[];
  final List<_RedoEntry> _redoStack = <_RedoEntry>[];
  int _fileRevision = 0;
  late final _fileHandoff = widget.fileHandoff ?? createGraphFileHandoff();
  bool _applyingHistory = false;
  GraphPoint? _activeWallStart;
  GraphPoint? _activePathStartPoint;
  GraphPoint? _pendingCurveControlPoint;
  WallSegment? _previewSegment;
  int? _activePathStartSegmentIndex;
  _EditorSnapshot? _structureStartSnapshot;
  String _canvasStatus = 'Draw Structure: tap corners or drag a rectangle';
  _Selection? _selection;
  _Selection? _explicitOverlapSelection;
  Offset? _explicitOverlapPoint;
  bool _gridVisible = true;
  bool _snapToGrid = true;
  static const bool _snapToObjects = false;
  _SidePanelMode? _sidePanelMode;
  bool _layersCollapsed = true;
  bool _mainToolbarCollapsed = false;
  bool _toolsLayoutInitialized = false;
  Size? _editorViewportSize;
  String? _canvasNotice;
  SnackBarAction? _canvasNoticeAction;
  Timer? _canvasNoticeTimer;

  bool get _compactEditor => MediaQuery.sizeOf(context).shortestSide < 600;
  double get _mainToolbarWidth => 208;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_toolsLayoutInitialized) {
      _mainToolbarCollapsed = _compactEditor;
      _toolsLayoutInitialized = true;
    }
    if (_compactEditor && _sidePanelMode != null) _mainToolbarCollapsed = true;
  }

  bool _quickToolbarCollapsed = false;
  bool get _drawingActive =>
      _activeWallStart != null ||
      _draftFreehandPoints.isNotEmpty ||
      (_shapeDrawStart != null && _pointerTravel > _tapMovementLimit);
  List<CanvasToolbarAction> _quickToolbarActions = const [
    CanvasToolbarAction.tool(CanvasTool.select),
    CanvasToolbarAction.tool(CanvasTool.pan),
    CanvasToolbarAction.tool(CanvasTool.text),
    CanvasToolbarAction.preset(GraphDrawingPreset.mainStructure),
    CanvasToolbarAction.marker(GraphMarkerType.treatmentNote),
  ];

  Offset? _pointerDownPosition;
  _Selection? _pointerDownHitSelection;
  _Selection? _hoverSelection;
  double _pointerTravel = 0;
  int _activePointerCount = 0;
  GraphPoint? _pointerDownActiveWallStart;
  WallSegment? _pointerDownPreviewSegment;
  GraphPoint? _pointerDownActivePathStartPoint;
  int? _pointerDownActivePathStartSegmentIndex;
  Duration? _lastTapTime;
  Duration _inputTime = Duration.zero;
  Offset? _lastTapSceneOffset;
  _DragTarget? _activeDragTarget;
  List<WallSegment>? _dragOriginalWallSegments;
  List<GraphAnnotation>? _dragOriginalAnnotations;
  List<GraphShape>? _dragOriginalShapes;
  List<FreehandStroke>? _dragOriginalFreehandStrokes;
  List<TraceGeometry>? _dragOriginalTraces;
  GraphPoint? _dragOriginalActiveWallStart;
  GraphPoint? _dragOriginalActivePathStartPoint;
  int? _dragOriginalActivePathStartSegmentIndex;
  bool _dragMoved = false;
  Offset? _shapeDrawStart;
  Offset? _shapeDrawCurrent;
  List<GraphPoint> _draftFreehandPoints = <GraphPoint>[];
  _ClipboardItem? _clipboardItem;
  bool _draggingLineTool = false;
  bool _lineDragStartedNewPath = false;
  bool _spacePanActive = false;
  GraphPoint? _treatmentCalloutTip;
  Offset? _treatmentCalloutBox;
  _CalloutKind? _activeCalloutKind;
  final TextEditingController _inlineTextController = TextEditingController();
  final FocusNode _inlineTextFocusNode = FocusNode();
  int? _inlineTextAnnotationIndex;
  int? _inlineTextShapeIndex;
  _EditorSnapshot? _inlineShapeSnapshot;
  GraphAnnotation? _inlineTextPreviousAnnotation;
  bool _inlineTextIsNew = false;
  bool _initialCanvasCentered = false;
  final Set<int> _shortcutPanPointers = <int>{};
  Color _selectedMarkerColor = GraphMarkerType.mudTube.defaultColor;
  double _selectedMarkerSize = 1;
  final Map<GraphDrawingPreset, _DrawingStyleDefaults> _drawingPresetDefaults =
      {
    for (final preset in GraphDrawingPreset.values)
      preset: _DrawingStyleDefaults.fromPreset(preset),
  };
  final Map<GraphMarkerType, _MarkerStyleDefaults> _markerDefaults = {
    for (final markerType in GraphMarkerType.values)
      markerType: _MarkerStyleDefaults.fromMarkerType(markerType),
  };
  late final MarkerDefaultsStore _markerDefaultsStore;
  Color? _defaultShapeFillColor = _ShapeFillChoice.lime.color;
  double _defaultShapeFillOpacity = _ShapeFillChoice.lime.opacity;
  Color _defaultShapeBorderColor = _ShapeBorderChoice.darkGreen.color;
  double _defaultShapeBorderWidth = 3;
  GraphShapePattern _defaultShapePattern = GraphShapePattern.none;
  Color _defaultLineColor = const Color(0xFF214D38);
  double _defaultLineWidth = 5;
  LinePattern _defaultLinePattern = LinePattern.solid;
  Color _defaultArrowColor = const Color(0xFF214D38);
  double _defaultArrowWidth = 5;
  LinePattern _defaultArrowPattern = LinePattern.solid;
  double _defaultTextFontSize = 20.4;
  Color _defaultTextColor = const Color(0xFFCC2000);
  Color _defaultTextBackground = const Color(0xFFFFEB00);
  Color _defaultTextBorder = Colors.black;
  bool _defaultTextBold = true;
  Color _defaultFreehandColor = const Color(0xFF214D38);
  double _defaultFreehandWidth = 4;
  double _defaultFreehandOpacity = 0.95;
  CanvasTool get _selectedTool => _interaction.primaryTool;
  GraphMarkerType get _selectedMarkerType => _interaction.markerType;
  bool get _isTreatmentNoteTool =>
      _selectedTool == CanvasTool.marker &&
      _selectedMarkerType == GraphMarkerType.treatmentNote;
  _CalloutKind? get _selectedCalloutKind {
    if (_isTreatmentNoteTool) return _CalloutKind.treatment;
    if (_selectedTool == CanvasTool.callout) return _CalloutKind.annotation;
    return null;
  }

  bool get _isInlineTextEditing =>
      _inlineTextAnnotationIndex != null || _inlineTextShapeIndex != null;
  GraphDrawingPreset get _selectedStructureType => _interaction.structureType;
  GraphDrawingPreset? get _selectedDrawingPreset =>
      _selectedTool == CanvasTool.structure ? _selectedStructureType : null;
  List<WallSegment> get _wallSegments => _document.wallSegments;
  set _wallSegments(List<WallSegment> value) =>
      _document.replaceWallSegments(value);

  List<GraphAnnotation> get _annotations => _document.annotations;
  set _annotations(List<GraphAnnotation> value) =>
      _document.replaceAnnotations(value);

  List<GraphShape> get _shapes => _document.shapes;
  set _shapes(List<GraphShape> value) => _document.replaceShapes(value);

  List<FreehandStroke> get _freehandStrokes => _document.freehandStrokes;
  set _freehandStrokes(List<FreehandStroke> value) =>
      _document.replaceFreehandStrokes(value);

  List<TraceGeometry> get _traces => _document.traces;

  bool get _traceLayerVisible => _document.layer('trace').visible;

  Map<_GraphLayer, _LayerSettings> get _layerSettings => {
        for (final layer in _GraphLayer.values)
          layer: _LayerSettings(
            visible: _document.layer(layer.name).visible,
            locked: _document.layer(layer.name).locked,
          ),
      };

  ui.Image? _lockedLogo;
  Future<void>? _lockedLogoReady;

  Future<void> _loadLockedLogo() async {
    final logo = await LockedGraphWatermark.loadLogo();
    if (!mounted) {
      logo.dispose();
      return;
    }
    setState(() => _lockedLogo = logo);
  }

  void _paintLockedWatermark(Canvas canvas, Size size) {
    LockedGraphWatermark.paint(canvas,
        locked: widget.verifiedFinalization != null,
        structureBounds: LockedGraphWatermark.structureBounds(_document,
            includeFreehand:
                !widget.presentationMode || widget.completePackagePreview),
        logo: _lockedLogo);
  }

  @override
  void initState() {
    super.initState();
    _document = widget.document ?? GraphDocument.forJob(widget.job!);
    if (widget.verifiedFinalization != null) {
      _lockedLogoReady = _loadLockedLogo();
    }
    _repository = widget.repository is GraphDraftEditorRepository
        ? widget.repository!
        : widget.cloudDraftSession == null
            ? widget.repository ?? MemoryGraphRepository()
            : GraphDraftEditorRepository(widget.cloudDraftSession!);
    _photoPicker = widget.photoPicker ?? createGraphPhotoPicker();
    _portalService = widget.portalService ?? createBugManPortalService();
    final portalKey = widget.portalKey?.trim();
    _portalKey = portalKey == '' ? null : portalKey;
    _interaction = EditorInteractionController();
    _transformationController.addListener(_viewportChanged);
    _document.addListener(_handleDocumentChanged);
    _observedCloudSession = _cloudSession;
    _cloudSession?.addListener(_cloudChanged);
    _cloudSession?.workspace.account.addListener(_cloudChanged);

    _markerDefaultsStore =
        widget.markerDefaultsStore ?? createMarkerDefaultsStore();
    _loadPersistedMarkerDefaults();
    if (widget.presentationMode && _portalKey != null) {
      _stopPresentationExport = listenForPresentationExport(
        graphKey: _portalKey!,
        capture: _capturePresentationPng,
      );
    }
  }

  /// Merges any previously saved "Set as Default" marker styles into
  /// [_markerDefaults]. Runs synchronously during [initState], before the
  /// first frame, so newly-placed markers immediately reflect saved defaults.
  /// This only changes which style is pre-selected for markers placed from
  /// now on — it never touches annotations that already exist in the
  /// document, since those already carry their own baked-in color/size.
  void _loadPersistedMarkerDefaults() {
    final saved = _markerDefaultsStore.load();
    if (saved == null || saved.isEmpty) {
      return;
    }
    for (final entry in saved.entries) {
      GraphMarkerType markerType;
      try {
        markerType = GraphMarkerType.values.byName(entry.key);
      } catch (_) {
        continue; // Unknown/renamed marker type in older saved data; skip it.
      }
      final colorValue = entry.value['color'];
      final sizeValue = entry.value['size'];
      if (colorValue is! int || sizeValue is! num) {
        continue;
      }
      _markerDefaults[markerType] = _MarkerStyleDefaults(
        color: Color(colorValue),
        size: sizeValue.toDouble(),
      );
    }
  }

  /// Persists the current [_markerDefaults] map so "Set as Default" choices
  /// survive app restarts/page reloads.
  void _persistMarkerDefaults() {
    final serialized = <String, Map<String, Object?>>{
      for (final entry in _markerDefaults.entries)
        entry.key.name: {
          'color': entry.value.color.toARGB32(),
          'size': entry.value.size,
        },
    };
    _markerDefaultsStore.save(serialized);
  }

  bool _cloudCaptureScheduled = false;
  GraphDraftEditorSession? _observedCloudSession;
  GraphDraftEditorSession? get _cloudSession =>
      _repository is GraphDraftEditorRepository ? _repository.session : null;
  void _cloudChanged() {
    if (!mounted) return;
    setState(() {});
    if (_cloudSession?.workspace.account.active == false) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        // Remove stale action sheets without popping guarded editor pages.
        Navigator.of(context).popUntil((route) => route is PageRoute);
      });
    }
  }

  void _scheduleCloudCapture() {
    if (_document.requiresStationWorkspace ||
        _cloudSession == null ||
        _cloudCaptureScheduled) {
      return;
    }
    _cloudCaptureScheduled = true;
    Future<void>.microtask(() async {
      _cloudCaptureScheduled = false;
      if (!mounted || _document.requiresStationWorkspace) return;
      final repository = _repository as GraphDraftEditorRepository;
      final session = await repository.ensureSession(
        _document,
        blobs: _pendingPhotoBlobs,
      );
      if (!mounted) return;
      if (session.id != _document.id) {
        _scheduleCloudCapture();
        return;
      }
      if (_observedCloudSession != session) {
        _observedCloudSession?.removeListener(_cloudChanged);
        session.addListener(_cloudChanged);
      }
      _observedCloudSession = session;
      session.capture(
        _document.toJson(),
        pendingBlobs: _pendingPhotoBlobs,
        deletedBlobKeys: _deletedPhotoBlobKeys,
        portalKey: _portalKey,
      );
    });
  }

  Future<void> _showCloudSync() async {
    if (_publicationInFlight) {
      _showCanvasMessage('A graph save is already in progress.');
      return;
    }
    final session = _cloudSession;
    if (session == null) return;
    final fork = await showGraphDraftSyncPanel(context, session);
    if (!mounted || fork == null || _publicationInFlight) {
      return;
    }
    final repository = _repository as GraphDraftEditorRepository;
    session.removeListener(_cloudChanged);
    repository.session = fork;
    fork.addListener(_cloudChanged);
    _observedCloudSession = fork;
    final old = _document;
    old.removeListener(_handleDocumentChanged);
    setState(() {
      _document = GraphDocument.fromJson(fork.documentJson);
      _document.addListener(_handleDocumentChanged);
      _portalKey = null;
    });
    old.dispose();
    _scheduleCloudCapture();
  }

  void _handleDocumentChanged() {
    _scheduleCloudCapture();
    _fileRevision += 1;
    if (!_applyingHistory && _document.isDirty && _redoStack.isNotEmpty) {
      _redoStack.clear();
    }
  }

  @override
  void dispose() {
    _canvasNoticeTimer?.cancel();
    _lockedLogo?.dispose();
    _contextTouchTimer?.cancel();
    _stopPresentationExport?.call();
    final cloud = _cloudSession;
    cloud?.removeListener(_cloudChanged);
    cloud?.workspace.account.removeListener(_cloudChanged);
    _observedCloudSession?.removeListener(_cloudChanged);
    if (cloud != null &&
        cloud.id == _document.id &&
        !_document.requiresStationWorkspace) {
      cloud.capture(
        _document.toJson(),
        pendingBlobs: _pendingPhotoBlobs,
        deletedBlobKeys: _deletedPhotoBlobKeys,
        portalKey: _portalKey,
      );
      unawaited(cloud.retry());
    }
    _document.removeListener(_handleDocumentChanged);
    _document.dispose();
    _interaction.dispose();
    _editorFocusNode.dispose();
    _inlineTextController.dispose();
    _inlineTextFocusNode.dispose();
    _transformationController.dispose();
    super.dispose();
  }

  void _completeDraftBeforeToolSwitch() {
    if (_selectedTool != CanvasTool.structure ||
        _interaction.drawingSession != EditorDrawingSession.plottingStructure) {
      return;
    }
    final count = _wallSegments.length -
        (_activePathStartSegmentIndex ?? _wallSegments.length);
    if (count >= 2) {
      _finishStructurePath();
    } else {
      _cancelActiveStructure();
    }
  }

  void _selectTool(CanvasTool tool) {
    _sketchFirst = false;
    _contextSketchOrigin = null;
    _finishInlineTextEditing();
    _completeDraftBeforeToolSwitch();
    setState(() {
      _lastTapTime = null;
      _lastTapSceneOffset = null;
      _interaction.selectTool(tool);
      if (_compactEditor) _mainToolbarCollapsed = true;
      _canvasStatus = _toolStatus(tool);
      _previewSegment = null;
    });
    _editorFocusNode.requestFocus();
  }

  void _selectMarker(GraphMarkerType markerType) {
    _sketchFirst = false;
    _completeDraftBeforeToolSwitch();
    if (markerType == GraphMarkerType.treatmentArea) {
      _selectDrawingPreset(GraphDrawingPreset.treatmentArea);
      return;
    }
    final markerDefault = _markerDefaultsFor(markerType);
    setState(() {
      _lastTapTime = null;
      _lastTapSceneOffset = null;
      _interaction.selectMarker(markerType);
      if (_compactEditor) _mainToolbarCollapsed = true;
      _selectedMarkerColor = markerDefault.color;
      _selectedMarkerSize = markerDefault.size;
      _canvasStatus = '${markerType.label}: tap to place';
      _previewSegment = null;
    });
    _editorFocusNode.requestFocus();
  }

  Offset? _contextSketchOrigin;
  bool _sketchFirst = false;
  bool _classifying = false;

  GraphDrawingPreset _lastClassification = GraphDrawingPreset.mainStructure;
  String _lastCustomDescription = '';

  Future<void> _classifySketch(int index, {bool editing = false}) async {
    if ((!_sketchFirst && !editing) ||
        _classifying ||
        index >= _shapes.length) {
      return;
    }
    _classifying = true;
    final shape = _shapes[index];
    final initial =
        editing ? shape.preset ?? _lastClassification : _lastClassification;
    final choice = await showDialog<ShapeClassificationChoice>(
      context: context,
      builder: (context) => ShapeClassificationDialog(
        initial: initial == GraphDrawingPreset.measurementLine
            ? GraphDrawingPreset.mainStructure
            : initial,
        description: editing
            ? shape.extraProperties['description']?.toString() ?? ''
            : _lastCustomDescription,
        editing: editing,
      ),
    );
    _classifying = false;
    if (!mounted || choice == null || index >= _shapes.length) return;
    if (choice.undo) {
      _undoLastAction();
      return;
    }
    final preset = choice.preset!;
    final description =
        preset == GraphDrawingPreset.custom ? choice.description : null;
    if (editing) _recordSnapshotUndo();
    final defaults = _drawingDefaultsFor(preset);
    setState(() {
      _shapes = [..._shapes]..[index] = shape.copyWith(
          name: description ?? preset.label,
          preset: preset,
          fillColor: defaults.fillColor,
          fillOpacity: shape.closed ? defaults.fillOpacity : 0,
          borderColor: defaults.borderColor,
          borderWidth: defaults.borderWidth,
          pattern: defaults.pattern,
          extraProperties: {
            ...shape.extraProperties,
            if (description != null) 'description': description,
          },
        );
      _lastClassification = preset;
      _lastCustomDescription = description ?? '';
      _canvasStatus = '${description ?? preset.label} classified';
    });
    _editorFocusNode.requestFocus();
  }

  Future<void> _selectDrawingPreset(GraphDrawingPreset preset,
      {bool chooseGeometry = true}) async {
    _sketchFirst = false;
    // Retained only for loading saved legacy measurement shapes.
    if (preset == GraphDrawingPreset.measurementLine) return;

    if (preset == GraphDrawingPreset.mainStructure && chooseGeometry) {
      final tool = await showDialog<CanvasTool>(
        context: context,
        builder: (context) => SimpleDialog(
          title: const Text('Sketch Structure / Area'),
          children: [
            for (final entry in const {
              CanvasTool.rectangle: 'Rectangle',
              CanvasTool.structure: 'Polygon',
              CanvasTool.curve: 'Curved line',
              CanvasTool.wall: 'Straight line',
            }.entries)
              SimpleDialogOption(
                onPressed: () => Navigator.pop(context, entry.key),
                child: Text(entry.value),
              ),
          ],
        ),
      );
      if (tool == null || !mounted) return;
      _selectTool(tool);
      _sketchFirst = true;
      if (tool != CanvasTool.structure) return;
      preset = GraphDrawingPreset.mainStructure;
    }
    if (_selectedTool == CanvasTool.structure &&
        _interaction.drawingSession == EditorDrawingSession.plottingStructure) {
      _completeDraftBeforeToolSwitch();
    }
    setState(() {
      _lastTapTime = null;
      _lastTapSceneOffset = null;
      _interaction.selectStructure(preset);
      if (_compactEditor) _mainToolbarCollapsed = true;
      _activeWallStart = null;
      _activePathStartPoint = null;
      _activePathStartSegmentIndex = null;
      _pendingCurveControlPoint = null;
      _previewSegment = null;
      _canvasStatus = _sketchFirst
          ? 'Sketch: click each corner, then Close Shape'
          : '${preset.label}: click each corner, then Close Shape';
    });
    _editorFocusNode.requestFocus();
  }

  void _activateToolbarAction(CanvasToolbarAction action) {
    switch (action.kind) {
      case CanvasToolbarActionKind.tool:
        _selectTool(action.tool!);
      case CanvasToolbarActionKind.preset:
        _selectDrawingPreset(action.preset!);
      case CanvasToolbarActionKind.marker:
        _selectMarker(action.marker!);
    }
  }

  void _inspectToolbarAction(CanvasToolbarAction action) {
    _activateToolbarAction(action);
  }

  void _addQuickToolbarAction(CanvasToolbarAction action) {
    if (_quickToolbarActions.contains(action)) {
      _showCanvasMessage('${action.label} is already in quick tools');
      return;
    }
    if (_quickToolbarActions.length >= 8) {
      _showCanvasMessage('Quick tools can hold up to 8 tools');
      return;
    }
    setState(() {
      _quickToolbarActions = [..._quickToolbarActions, action];
      _canvasStatus = '${action.label} added to quick tools';
    });
  }

  void _resetQuickToolbar() {
    setState(() {
      _quickToolbarActions = const [
        CanvasToolbarAction.tool(CanvasTool.select),
        CanvasToolbarAction.tool(CanvasTool.pan),
        CanvasToolbarAction.tool(CanvasTool.text),
        CanvasToolbarAction.preset(GraphDrawingPreset.mainStructure),
        CanvasToolbarAction.marker(GraphMarkerType.treatmentNote),
      ];
      _canvasStatus = 'Quick tools reset';
    });
  }

  _MarkerStyleDefaults _markerDefaultsFor(GraphMarkerType markerType) {
    return _markerDefaults[markerType] ??
        _MarkerStyleDefaults.fromMarkerType(markerType);
  }

  _DrawingStyleDefaults _drawingDefaultsFor(GraphDrawingPreset preset) {
    return _drawingPresetDefaults[preset] ??
        _DrawingStyleDefaults.fromPreset(preset);
  }

  _DrawingStyleDefaults? get _selectedDrawingDefaults {
    final preset = _selectedDrawingPreset;
    return preset == null ? null : _drawingDefaultsFor(preset);
  }

  Color get _currentLineColor =>
      _selectedDrawingDefaults?.lineColor ??
      (_selectedTool == CanvasTool.arrow
          ? _defaultArrowColor
          : _defaultLineColor);

  double get _currentLineWidth =>
      _selectedDrawingDefaults?.lineWidth ??
      (_selectedTool == CanvasTool.arrow
          ? _defaultArrowWidth
          : _defaultLineWidth);

  LinePattern get _currentLinePattern =>
      _selectedDrawingDefaults?.linePattern ??
      (_selectedTool == CanvasTool.arrow
          ? _defaultArrowPattern
          : _defaultLinePattern);

  Color? get _currentShapeFillColor =>
      _selectedDrawingDefaults?.fillColor ?? _defaultShapeFillColor;

  double get _currentShapeFillOpacity =>
      _selectedDrawingDefaults?.fillOpacity ?? _defaultShapeFillOpacity;

  Color get _currentShapeBorderColor =>
      _selectedDrawingDefaults?.borderColor ?? _defaultShapeBorderColor;

  double get _currentShapeBorderWidth =>
      _selectedDrawingDefaults?.borderWidth ?? _defaultShapeBorderWidth;

  GraphShapePattern get _currentShapePattern =>
      _selectedDrawingDefaults?.pattern ?? _defaultShapePattern;

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (_isInlineTextEditing &&
        event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.escape) {
      final index = _inlineTextAnnotationIndex!;
      setState(() {
        if (_inlineTextIsNew && index < _annotations.length) {
          _annotations = [..._annotations]..removeAt(index);
          _selection = null;
          _interaction.setSelected(null);
        }
        _clearInlineTextEditing();
        _canvasStatus = 'Text editing cancelled';
      });
      _editorFocusNode.requestFocus();
      return KeyEventResult.handled;
    }
    final focusedContext = FocusManager.instance.primaryFocus?.context;
    if (focusedContext != null &&
        (focusedContext.widget is EditableText ||
            focusedContext.findAncestorWidgetOfExactType<EditableText>() !=
                null)) {
      return KeyEventResult.ignored;
    }

    // Descendant buttons, menus and fields own their activation/traversal keys.
    // Canvas shortcuts apply only after the canvas itself requests focus.
    if (!_editorFocusNode.hasPrimaryFocus) {
      if (_spacePanActive &&
          event is KeyUpEvent &&
          event.logicalKey == LogicalKeyboardKey.space) {
        setState(() => _spacePanActive = false);
      }
      return KeyEventResult.ignored;
    }

    if (event.logicalKey == LogicalKeyboardKey.space) {
      final nextValue = event is KeyDownEvent || event is KeyRepeatEvent;
      if (_spacePanActive != nextValue) {
        setState(() => _spacePanActive = nextValue);
      }
      return KeyEventResult.handled;
    }

    if (event is! KeyDownEvent) {
      return KeyEventResult.ignored;
    }

    final isControlPressed = HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed;
    final key = event.logicalKey;

    if (isControlPressed && key == LogicalKeyboardKey.keyZ) {
      if (HardwareKeyboard.instance.isShiftPressed) {
        _redoLastAction();
      } else {
        _undoLastAction();
      }
      return KeyEventResult.handled;
    }

    if (isControlPressed && key == LogicalKeyboardKey.keyY) {
      _redoLastAction();
      return KeyEventResult.handled;
    }

    if (isControlPressed && key == LogicalKeyboardKey.keyD) {
      _duplicateSelection();
      return KeyEventResult.handled;
    }

    if (isControlPressed && key == LogicalKeyboardKey.keyC) {
      _copySelection();
      return KeyEventResult.handled;
    }

    if (isControlPressed && key == LogicalKeyboardKey.keyV) {
      _pasteClipboard();
      return KeyEventResult.handled;
    }

    if (key == LogicalKeyboardKey.delete ||
        key == LogicalKeyboardKey.backspace) {
      _deleteSelection();
      return KeyEventResult.handled;
    }

    if (isControlPressed) {
      return KeyEventResult.ignored;
    }

    if (key == LogicalKeyboardKey.enter &&
        _selectedTool == CanvasTool.structure) {
      _finishStructurePath();
      return KeyEventResult.handled;
    }
    if (_sketchFirst &&
        key == LogicalKeyboardKey.enter &&
        (_selectedTool == CanvasTool.wall ||
            _selectedTool == CanvasTool.curve)) {
      _finishWallPath(autoFinish: true);
      return KeyEventResult.handled;
    }

    if (key == LogicalKeyboardKey.escape) {
      _cancelActiveDrawing();
      return KeyEventResult.handled;
    }

    if (key == LogicalKeyboardKey.keyV) {
      _selectTool(CanvasTool.select);
    } else if (key == LogicalKeyboardKey.keyH) {
      _selectTool(CanvasTool.pan);
    } else if (key == LogicalKeyboardKey.keyB) {
      _selectDrawingPreset(_selectedStructureType, chooseGeometry: false);
    } else if (key == LogicalKeyboardKey.keyR) {
      _selectTool(CanvasTool.rectangle);
    } else if (key == LogicalKeyboardKey.keyS) {
      _selectTool(CanvasTool.square);
    } else if (key == LogicalKeyboardKey.keyC) {
      _selectTool(CanvasTool.circle);
    } else if (key == LogicalKeyboardKey.keyE) {
      _selectTool(CanvasTool.ellipse);
    } else if (key == LogicalKeyboardKey.keyG) {
      _selectTool(CanvasTool.triangle);
    } else if (key == LogicalKeyboardKey.keyL) {
      _selectTool(CanvasTool.wall);
    } else if (key == LogicalKeyboardKey.keyA) {
      _selectTool(CanvasTool.arrow);
    } else if (key == LogicalKeyboardKey.keyF) {
      _selectTool(CanvasTool.freehand);
    } else if (key == LogicalKeyboardKey.keyM) {
      _selectTool(CanvasTool.marker);
    } else if (key == LogicalKeyboardKey.keyT) {
      _selectTool(CanvasTool.text);
    } else if (key == LogicalKeyboardKey.keyP) {
      _togglePropertiesCollapsed();
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  void _cancelActiveDrawing() {
    if (_selectedTool == CanvasTool.structure &&
        _interaction.drawingSession == EditorDrawingSession.plottingStructure) {
      _cancelActiveStructure();
      return;
    }

    setState(() {
      _shapeDrawStart = null;
      _shapeDrawCurrent = null;
      _draftFreehandPoints = <GraphPoint>[];
      _activeWallStart = null;
      _activePathStartPoint = null;
      _activePathStartSegmentIndex = null;
      _pendingCurveControlPoint = null;
      _previewSegment = null;
      _interaction.setDrawingSession(EditorDrawingSession.idle);
      _canvasStatus = 'Drawing cancelled';
    });
  }

  String _toolStatus(CanvasTool tool) {
    switch (tool) {
      case CanvasTool.select:
        return 'Select selected: click or drag objects';
      case CanvasTool.pan:
        return 'Pan selected: drag the canvas';
      case CanvasTool.structure:
        return _activeWallStart == null
            ? '${_selectedStructureType.label}: click the first corner'
            : '${_selectedStructureType.label}: click the next corner';
      case CanvasTool.rectangle:
        return 'Rectangle selected: tap or drag on the graph';
      case CanvasTool.square:
        return 'Square selected: tap or drag on the graph';
      case CanvasTool.circle:
        return 'Circle selected: tap or drag on the graph';
      case CanvasTool.ellipse:
        return 'Ellipse selected: tap or drag on the graph';
      case CanvasTool.triangle:
        return 'Triangle selected: tap or drag on the graph';
      case CanvasTool.wall:
        return _activeWallStart == null
            ? 'Line selected: tap a start point'
            : 'Line selected: tap the next point';
      case CanvasTool.arrow:
        return _activeWallStart == null
            ? 'Arrow selected: tap a start point'
            : 'Arrow selected: tap the arrow end';
      case CanvasTool.curve:
        return _activeWallStart == null
            ? 'Curve selected: tap a start point'
            : _pendingCurveControlPoint == null
                ? 'Curve selected: tap the bend point'
                : 'Curve selected: tap the curve end';
      case CanvasTool.freehand:
        return 'Freehand selected: drag to sketch';
      case CanvasTool.callout:
        return 'Callout Box selected: drag from the point you want to label';
      case CanvasTool.marker:
        return 'Marker selected: tap the graph';
      case CanvasTool.photo:
        return 'Photo selected: tap the graph';
      case CanvasTool.text:
        return 'Inspection Note selected: tap the graph';
    }
  }

  Timer? _contextTouchTimer;
  Offset? _contextTouchStart;
  bool _contextTouchOpened = false;

  void _handlePointerDown(PointerDownEvent event) {
    _inputTime = event.timeStamp == Duration.zero
        ? SchedulerBinding.instance.currentSystemFrameTimeStamp
        : event.timeStamp;

    if (event.kind == PointerDeviceKind.touch &&
        (_selectedTool == CanvasTool.select ||
            _interaction.drawingSession == EditorDrawingSession.idle) &&
        !_isInlineTextEditing) {
      _contextTouchTimer?.cancel();
      _contextTouchStart = event.localPosition;
      _contextTouchTimer = Timer(const Duration(milliseconds: 550), () {
        if (!mounted || _activePointerCount != 1) return;
        _contextTouchOpened = true;
        _finishActiveDrag();
        _resetPointerGesture();
        _showContextMenu(
          event.position,
          _scenePoint(event.localPosition),
        );
      });
    }

    if (_isInlineTextEditing) {
      return;
    }
    _editorFocusNode.requestFocus();
    if (event.buttons == kSecondaryMouseButton) {
      if (_removeLatestDraftPoint()) {
        return;
      }
      final sceneOffset = _scenePoint(event.localPosition);
      _showContextMenu(event.position, sceneOffset);
      return;
    }

    if (_spacePanActive && event.buttons == kPrimaryMouseButton) {
      _shortcutPanPointers.add(event.pointer);
      return;
    }

    _activePointerCount += 1;

    if (_activePointerCount >= 2) {
      if (!_multiTouchPanning) {
        _multiTouchPanning = true;
        _cancelDrawingGestureForSelection();
        _previewSegment = _pointerDownPreviewSegment;
        _treatmentCalloutTip = null;
        _treatmentCalloutBox = null;
        _activeCalloutKind = null;
        _resetPointerGesture();
      }
      return;
    }

    if (_activePointerCount == 1) {
      _pointerDownPosition = event.localPosition;
      _pointerTravel = 0;
      _pointerDownActiveWallStart = _activeWallStart;
      _pointerDownPreviewSegment = _previewSegment;
      _pointerDownActivePathStartPoint = _activePathStartPoint;
      _pointerDownActivePathStartSegmentIndex = _activePathStartSegmentIndex;
      final sceneOffset = _scenePoint(event.localPosition);
      _interaction.pointerDown(sceneOffset);

      final calloutKind = _selectedCalloutKind;
      if (calloutKind != null && _isInsideCanvas(sceneOffset)) {
        setState(() {
          _treatmentCalloutTip = GraphPoint.fromOffset(sceneOffset);
          _treatmentCalloutBox = sceneOffset;
          _activeCalloutKind = calloutKind;
          _canvasStatus = calloutKind == _CalloutKind.treatment
              ? 'Treatment Note: drag outward to place the callout'
              : 'Callout Box: drag outward to place the note';
        });
        return;
      }
      if (_shouldFinishFromDoubleClick(sceneOffset)) {
        _pointerDownHitSelection = null;
        return;
      }
      final pointerPoint = GraphPoint.fromOffset(sceneOffset);
      final currentSelection = _selection;
      final overlapChoice = _overlapChoiceAt(pointerPoint);
      // A chooser preference belongs to one gesture at the chosen point.
      _explicitOverlapSelection = null;
      _explicitOverlapPoint = null;
      final selectedTarget = currentSelection == null || overlapChoice != null
          ? null
          : _dragTargetForSelection(currentSelection, pointerPoint);
      if (selectedTarget?.kind == _DragKind.calloutTip ||
          selectedTarget?.kind == _DragKind.calloutResize ||
          (_nearestAnnotationIndex(pointerPoint) == null &&
              (selectedTarget?.kind == _DragKind.wallEndpoint ||
                  selectedTarget?.kind == _DragKind.traceVertex ||
                  selectedTarget?.kind == _DragKind.traceRotation ||
                  selectedTarget?.kind == _DragKind.shapeResize ||
                  selectedTarget?.kind == _DragKind.shapeRotation))) {
        _pointerDownHitSelection = currentSelection;
        _startDragForSelection(currentSelection!, pointerPoint);
        return;
      }
      _pointerDownHitSelection = _selectedTool == CanvasTool.select
          ? overlapChoice ?? _selectionAt(pointerPoint)
          : null;

      final hitSelection = _pointerDownHitSelection;
      if (hitSelection != null) {
        setState(() {
          _selection = hitSelection;
          _interaction.setSelected(_interactionReference(hitSelection));
          _canvasStatus = _selectionStatus(hitSelection);
        });
        if (_isSelectionEditable(hitSelection)) {
          _startDragForSelection(
            hitSelection,
            GraphPoint.fromOffset(sceneOffset),
            allowHandles:
                overlapChoice == null && hitSelection == currentSelection,
          );
        }
        return;
      }

      if (_isPresetShapeTool(_selectedTool) || _canDragStructure) {
        _shapeDrawStart = _contextSketchOrigin ?? sceneOffset;
        _shapeDrawCurrent = sceneOffset;
        _contextSketchOrigin = null;
      } else if (_selectedTool == CanvasTool.freehand) {
        _startFreehandStroke(sceneOffset);
      } else if (_selectedTool == CanvasTool.wall ||
          _selectedTool == CanvasTool.arrow) {
        _startLineDrag(sceneOffset);
      }
    }
  }

  void _handlePointerMove(PointerMoveEvent event) {
    if (_contextTouchStart != null &&
        (event.localPosition - _contextTouchStart!).distance > 8) {
      _contextTouchTimer?.cancel();
      _contextTouchStart = null;
    }

    if (_multiTouchPanning || _activePointerCount >= 2) {
      return;
    }

    if (_shortcutPanPointers.contains(event.pointer)) {
      return;
    }
    final start = _pointerDownPosition;
    if (start == null) {
      return;
    }

    final distance = (event.localPosition - start).distance;
    if (distance > _pointerTravel) {
      _pointerTravel = distance;
    }

    if (_activeDragTarget != null) {
      if (_pointerTravel <= _tapMovementLimit) {
        return;
      }
      _interaction.beginDrag();
      final sceneOffset = _scenePoint(event.localPosition);
      if (_isInsideCanvas(sceneOffset)) {
        _moveActiveTarget(GraphPoint.fromOffset(sceneOffset));
      }
    } else if (_treatmentCalloutTip != null) {
      final sceneOffset = _scenePoint(event.localPosition);
      if (_isInsideCanvas(sceneOffset)) {
        setState(() => _treatmentCalloutBox = sceneOffset);
      }
    } else if ((_isPresetShapeTool(_selectedTool) || _canDragStructure) &&
        _shapeDrawStart != null &&
        _pointerTravel > _tapMovementLimit) {
      final sceneOffset = _scenePoint(event.localPosition);
      if (_isInsideCanvas(sceneOffset)) {
        setState(() {
          _shapeDrawCurrent = sceneOffset;
        });
      }
    } else if (_selectedTool == CanvasTool.freehand &&
        _draftFreehandPoints.isNotEmpty) {
      final sceneOffset = _scenePoint(event.localPosition);
      if (_isInsideCanvas(sceneOffset)) {
        _appendFreehandPoint(sceneOffset);
      }
    } else {
      final sceneOffset = _scenePoint(event.localPosition);
      if (_isInsideCanvas(sceneOffset)) {
        _updatePreviewSegment(sceneOffset);
      }
    }
  }

  void _handlePointerHover(PointerHoverEvent event) {
    final sceneOffset = _scenePoint(event.localPosition);
    if (_isInsideCanvas(sceneOffset)) {
      if (_selectedTool != CanvasTool.select) {
        if (_hoverSelection != null) {
          setState(() {
            _hoverSelection = null;
            _interaction.setHovered(null);
          });
        }
        _updatePreviewSegment(sceneOffset);
        return;
      }
      final nextHover = _selectionAt(GraphPoint.fromOffset(sceneOffset));
      if (nextHover != _hoverSelection) {
        setState(() {
          _hoverSelection = nextHover;
          _interaction.setHovered(
            nextHover == null ? null : _interactionReference(nextHover),
          );
        });
      }
      if (nextHover != null) {
        if (_previewSegment != null) {
          setState(() => _previewSegment = null);
        }
        return;
      }
      _updatePreviewSegment(sceneOffset);
    }
  }

  void _handlePointerUp(PointerUpEvent event) {
    _inputTime = event.timeStamp == Duration.zero
        ? SchedulerBinding.instance.currentSystemFrameTimeStamp
        : event.timeStamp;

    _contextTouchTimer?.cancel();
    _contextTouchStart = null;
    if (_contextTouchOpened) {
      _contextTouchOpened = false;
      _activePointerCount = 0;
      _resetPointerGesture();
      return;
    }

    if (_isInlineTextEditing) {
      return;
    }
    if (_shortcutPanPointers.remove(event.pointer)) {
      return;
    }
    final start = _pointerDownPosition;
    final wasSinglePointerTap = _activePointerCount == 1 &&
        start != null &&
        _pointerTravel <= _tapMovementLimit &&
        (event.localPosition - start).distance <= _tapMovementLimit;

    if (_activePointerCount > 0) {
      _activePointerCount -= 1;
    }

    final sceneOffset = _scenePoint(event.localPosition);

    // Once a second finger participates, every release belongs to navigation.
    if (_multiTouchPanning) {
      if (_activePointerCount == 0) {
        _multiTouchPanning = false;
        _resetPointerGesture();
      }
      return;
    }

    final treatmentCalloutTip = _treatmentCalloutTip;
    if (treatmentCalloutTip != null) {
      final calloutKind = _activeCalloutKind ?? _CalloutKind.treatment;
      setState(() {
        _treatmentCalloutTip = null;
        _treatmentCalloutBox = null;
        _activeCalloutKind = null;
      });
      if (_isInsideCanvas(sceneOffset) && _pointerTravel > _tapMovementLimit) {
        _completeCallout(treatmentCalloutTip, sceneOffset, calloutKind);
      } else {
        _showCanvasMessage(
          calloutKind == _CalloutKind.treatment
              ? 'Drag outward to place a Treatment Note callout'
              : 'Drag outward to place a Callout Box',
        );
      }
      if (_activePointerCount == 0) {
        _multiTouchPanning = false;
        _resetPointerGesture();
      }
      return;
    }

    if (_pointerDownHitSelection != null) {
      if (wasSinglePointerTap && _isDoubleClickNearLastTap(sceneOffset)) {
        final hitSelection = _pointerDownHitSelection!;
        if (hitSelection.kind == _SelectionKind.annotation) {
          final annotation = _annotations[hitSelection.index];
          if (annotation.kind == GraphAnnotationKind.photo) {
            _showPhotoGallery(annotation);
            _resetPointerGesture();
            _rememberTap(sceneOffset);
            return;
          }
        }
        if (hitSelection.kind == _SelectionKind.trace) {
          _openTraceWorkspace(editIndex: hitSelection.index);
          _resetPointerGesture();
          _rememberTap(sceneOffset);
          return;
        }
        if (_selectionOpensPropertiesOnDoubleClick(hitSelection)) {
          setState(() {
            _setSidePanel(_SidePanelMode.properties);
            _canvasStatus =
                '${_selectionStatus(hitSelection)} • Properties shown';
          });
          _resetPointerGesture();
          _rememberTap(sceneOffset);
          return;
        }
        if (_editSelectedObjectText()) {
          _resetPointerGesture();
          _rememberTap(sceneOffset);
          return;
        }
      }
      if (_dragMoved) {
        _finishActiveDrag();
      }
      _cancelDrawingGestureForSelection();
      _resetPointerGesture();
      _rememberTap(sceneOffset);
      return;
    }

    if (_canDragStructure && _shapeDrawStart != null && !wasSinglePointerTap) {
      _finishPresetShape(sceneOffset);
      _shapeDrawStart = null;
      _shapeDrawCurrent = null;
      _resetPointerGesture();
      return;
    }
    if (_selectedTool == CanvasTool.structure && wasSinglePointerTap) {
      _shapeDrawStart = null;
      _shapeDrawCurrent = null;
    }
    if (_isPresetShapeTool(_selectedTool) && _shapeDrawStart != null) {
      if (_isInsideCanvas(sceneOffset)) {
        _finishPresetShape(sceneOffset);
      }
      _shapeDrawStart = null;
      _shapeDrawCurrent = null;
      _pointerDownPosition = null;
      _pointerTravel = 0;
      _rememberTap(sceneOffset);
      return;
    }

    if (_selectedTool == CanvasTool.freehand &&
        _draftFreehandPoints.isNotEmpty) {
      _finishFreehandStroke();
      _pointerDownPosition = null;
      _pointerTravel = 0;
      _rememberTap(sceneOffset);
      return;
    }

    if (_draggingLineTool &&
        (_selectedTool == CanvasTool.wall ||
            _selectedTool == CanvasTool.arrow)) {
      if (_isInsideCanvas(sceneOffset) && _pointerTravel > _tapMovementLimit) {
        _finishDraggedLine(sceneOffset);
        _pointerDownPosition = null;
        _pointerTravel = 0;
        _draggingLineTool = false;
        _lineDragStartedNewPath = false;
        _rememberTap(sceneOffset);
        return;
      }
      final shouldHandleTap = !_lineDragStartedNewPath;
      _draggingLineTool = false;
      _lineDragStartedNewPath = false;
      if (shouldHandleTap &&
          _isInsideCanvas(sceneOffset) &&
          _shouldFinishFromDoubleClick(sceneOffset)) {
        _finishWallPath(closeShapeDefault: true, autoFinish: true);
        _rememberTap(sceneOffset);
        return;
      }
      if (shouldHandleTap && _isInsideCanvas(sceneOffset)) {
        _handleCanvasTap(sceneOffset);
      }
      _rememberTap(sceneOffset);
      return;
    }

    if (wasSinglePointerTap) {
      if (_isInsideCanvas(sceneOffset)) {
        if (_selectedTool == CanvasTool.select &&
            _isDoubleClickNearLastTap(sceneOffset) &&
            _editTextAt(sceneOffset)) {
          _rememberTap(sceneOffset);
          return;
        }

        if (_shouldFinishFromDoubleClick(sceneOffset)) {
          _finishWallPath(closeShapeDefault: true, autoFinish: true);
          _rememberTap(sceneOffset);
          return;
        }

        _handleCanvasTap(sceneOffset);
        _rememberTap(sceneOffset);
      }
    }

    if (_activePointerCount == 0) {
      _multiTouchPanning = false;
      _resetPointerGesture();
    }
  }

  void _resetPointerGesture() {
    _pointerDownPosition = null;
    _pointerDownHitSelection = null;
    _pointerTravel = 0;
    _activeDragTarget = null;
    _dragOriginalWallSegments = null;
    _dragOriginalAnnotations = null;
    _dragOriginalShapes = null;
    _dragOriginalFreehandStrokes = null;
    _dragOriginalTraces = null;
    _dragOriginalActiveWallStart = null;
    _dragOriginalActivePathStartPoint = null;
    _dragOriginalActivePathStartSegmentIndex = null;
    _dragMoved = false;
    _interaction.pointerUp();
  }

  void _rememberTap(Offset sceneOffset) {
    _lastTapTime = _inputTime;
    _lastTapSceneOffset = sceneOffset;
    if (mounted) setState(() {});
  }

  bool _shouldFinishFromDoubleClick(Offset sceneOffset) {
    if (_activeWallStart == null ||
        (_selectedTool != CanvasTool.structure &&
            _selectedTool != CanvasTool.wall &&
            _selectedTool != CanvasTool.arrow &&
            _selectedTool != CanvasTool.curve)) {
      return false;
    }

    return _isDoubleClickNearLastTap(sceneOffset);
  }

  bool _isDoubleClickNearLastTap(Offset sceneOffset) {
    final lastTapTime = _lastTapTime;
    final lastTapSceneOffset = _lastTapSceneOffset;
    if (lastTapTime == null || lastTapSceneOffset == null) {
      return false;
    }

    final withinTime = (_inputTime - lastTapTime) >= Duration.zero &&
        (_inputTime - lastTapTime) <= _doubleClickWindow;
    final nearLastTap = (sceneOffset - lastTapSceneOffset).distance <= 18;

    return withinTime && nearLastTap;
  }

  bool _editTextAt(Offset sceneOffset) {
    final textIndex = _findTextAnnotationIndex(sceneOffset);
    if (textIndex == null) {
      return false;
    }

    if (_isLayerLocked(_GraphLayer.inspections)) {
      _showCanvasMessage('Inspections layer is locked');
      return true;
    }

    _editTextAnnotation(textIndex);
    return true;
  }

  bool _selectionOpensPropertiesOnDoubleClick(_Selection selection) {
    if (selection.kind == _SelectionKind.shape) {
      return _shapes[selection.index].isStructure;
    }
    if (selection.kind == _SelectionKind.segment ||
        selection.kind == _SelectionKind.freehand ||
        selection.kind == _SelectionKind.trace) {
      return true;
    }
    if (selection.kind != _SelectionKind.annotation) {
      return false;
    }
    final annotation = _annotations[selection.index];
    return annotation.kind == GraphAnnotationKind.marker &&
        annotation.markerType != GraphMarkerType.treatmentNote;
  }

  void _handlePointerCancel(PointerCancelEvent event) {
    _contextTouchTimer?.cancel();
    _contextTouchStart = null;
    if (_contextTouchOpened) {
      _contextTouchOpened = false;
      _activePointerCount = 0;
      _resetPointerGesture();
      return;
    }

    if (_shortcutPanPointers.remove(event.pointer)) {
      return;
    }
    if (_activePointerCount > 0) {
      _activePointerCount -= 1;
    }

    if (_activePointerCount == 0) {
      _multiTouchPanning = false;
      _cancelDrawingGestureForSelection();
      _resetPointerGesture();
    }
  }

  void _cancelDrawingGestureForSelection() {
    setState(() {
      _shapeDrawStart = null;
      _shapeDrawCurrent = null;
      _draftFreehandPoints = <GraphPoint>[];
      _draggingLineTool = false;
      _lineDragStartedNewPath = false;
      _activeWallStart = _pointerDownActiveWallStart;
      _activePathStartPoint = _pointerDownActivePathStartPoint;
      _activePathStartSegmentIndex = _pointerDownActivePathStartSegmentIndex;
      _previewSegment = null;
    });
  }

  bool _isInsideCanvas(Offset sceneOffset) {
    return sceneOffset.dx.isFinite && sceneOffset.dy.isFinite;
  }

  void _paintScene(Canvas canvas, Size size, {bool interaction = true}) {
    _paintLockedWatermark(canvas, size);
    if (_traceLayerVisible) {
      TraceGeometryPainter(
        traces: _traces,
        selectedTraceIndex: interaction ? _selection?.traceIndex : null,
      ).paint(canvas, size);
    }
    _GraphOverlayPainter(
      sceneBounds: _sceneBounds,
      labels: _labels,
      screenMarkerMinimum: interaction,
      wallSegments: _wallSegments,
      annotations: _annotations,
      shapes: _shapes,
      freehandStrokes: _freehandStrokes,
      draftFreehandPoints: interaction ? _draftFreehandPoints : const [],
      previewShapeSegments: interaction ? _previewShapeSegments : const [],
      previewShape: interaction ? _previewShape : null,
      hiddenSegmentIndexes: _shapeSegmentIndexSet,
      selectedSegmentIndex: interaction ? _selection?.segmentIndex : null,
      selectedAnnotationIndex: interaction ? _selection?.annotationIndex : null,
      selectedShapeIndex: interaction ? _selection?.shapeIndex : null,
      selectedFreehandIndex: interaction ? _selection?.freehandIndex : null,
      hoveredSegmentIndex: null,
      hoveredAnnotationIndex: null,
      hoveredShapeIndex: null,
      hoveredFreehandIndex: null,
      activeWallStart: interaction ? _activeWallStart : null,
      previewSegment: interaction ? _previewSegment : null,
      treatmentCalloutTip: interaction ? _treatmentCalloutTip : null,
      treatmentCalloutBox: interaction ? _treatmentCalloutBox : null,
      activeCalloutKind: interaction ? _activeCalloutKind : null,
      structureVisible: _isLayerVisible(_GraphLayer.structure),
      shapesVisible: _isLayerVisible(_GraphLayer.structure) &&
          _isLayerVisible(_GraphLayer.shapes),
      inspectionsVisible: _isLayerVisible(_GraphLayer.inspections),
      treatmentVisible: _isLayerVisible(_GraphLayer.treatment),
      photosVisible: _isLayerVisible(_GraphLayer.photos),
    ).paint(canvas, size);
  }

  bool _removeLatestDraftPoint() {
    final startIndex = _activePathStartSegmentIndex;
    if (_activeWallStart == null || startIndex == null) {
      return false;
    }

    if (_selectedTool != CanvasTool.structure &&
        _selectedTool != CanvasTool.wall &&
        _selectedTool != CanvasTool.arrow &&
        _selectedTool != CanvasTool.curve) {
      return false;
    }

    if (_pendingCurveControlPoint != null) {
      setState(() {
        _pendingCurveControlPoint = null;
        _previewSegment = null;
        _canvasStatus = 'Latest plotted point removed';
      });
      return true;
    }

    if (_wallSegments.length > startIndex) {
      final removed = _wallSegments.last;
      setState(() {
        _wallSegments = _wallSegments.sublist(0, _wallSegments.length - 1);
        _activeWallStart = removed.start;
        _pendingCurveControlPoint = null;
        _previewSegment = null;
        if (_undoStack.isNotEmpty &&
            _undoStack.last.kind == _UndoKind.wallSegment) {
          _undoStack.removeLast();
        }
        _canvasStatus = 'Latest plotted point removed';
      });
      return true;
    }

    setState(() {
      if (_selectedTool == CanvasTool.structure &&
          _structureStartSnapshot != null) {
        _applyingHistory = true;
        _structureStartSnapshot!.restore(this);
        _applyingHistory = false;
        _structureStartSnapshot = null;
        _interaction.setDrawingSession(EditorDrawingSession.idle);
      } else {
        _activeWallStart = null;
        _activePathStartPoint = null;
        _activePathStartSegmentIndex = null;
        _pendingCurveControlPoint = null;
        if (_undoStack.isNotEmpty &&
            _undoStack.last.kind == _UndoKind.wallStart) {
          _undoStack.removeLast();
        }
      }
      _previewSegment = null;
      _canvasStatus = 'First plotted point removed';
    });
    return true;
  }

  void _handlePointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) {
      return;
    }
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isControlPressed || keyboard.isMetaPressed) {
      _translateViewport(dx: -event.scrollDelta.dy);
    } else if (keyboard.isShiftPressed) {
      _translateViewport(dy: -event.scrollDelta.dy);
    } else {
      final factor = math.exp(-event.scrollDelta.dy / 500);
      _zoomAt(event.localPosition, factor);
    }
  }

  void _zoomAt(Offset viewportPoint, double factor) {
    final currentScale = _transformationController.value.getMaxScaleOnAxis();
    final nextScale = (currentScale * factor).clamp(
      EditorViewport.minScale,
      EditorViewport.maxScale,
    );
    _transformationController.value = EditorViewport.zoomAt(
      _transformationController.value,
      viewportPoint,
      nextScale,
    );
  }

  void _translateViewport({double dx = 0, double dy = 0}) {
    final next = _transformationController.value.clone();
    next.setEntry(0, 3, next.entry(0, 3) + dx);
    next.setEntry(1, 3, next.entry(1, 3) + dy);
    _transformationController.value = next;
  }

  void _centerCanvasInViewport(Size viewportSize) {
    if (viewportSize.width <= 0 || viewportSize.height <= 0) return;
    final previous = _editorViewportSize;
    _editorViewportSize = viewportSize;
    if (_initialCanvasCentered) {
      if (previous != null && previous != viewportSize) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || _editorViewportSize != viewportSize) return;
          final wasFitted = _fittedViewport == _transformationController.value;
          // Refit only an existing fitted view. User zoom and pan keep their
          // scale and scene center when a dock or the keyboard changes size.
          if (_compactEditor && wasFitted) {
            _fitDrawing();
            return;
          }
          final matrix = _transformationController.value.clone();
          matrix.setEntry(0, 3,
              matrix.entry(0, 3) + (viewportSize.width - previous.width) / 2);
          matrix.setEntry(1, 3,
              matrix.entry(1, 3) + (viewportSize.height - previous.height) / 2);
          _transformationController.value = matrix;
          if (wasFitted) _fittedViewport = matrix.clone();
        });
      }
      return;
    }
    _initialCanvasCentered = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (widget.presentationMode && widget.presentationFitToContent) {
        _fitPresentationInViewport(viewportSize);
        return;
      }
      if (widget.fitToContentOnOpen &&
          (_wallSegments.isNotEmpty || _shapes.isNotEmpty ||
              _annotations.isNotEmpty || _freehandStrokes.isNotEmpty ||
              _traces.isNotEmpty)) {
        _fitDrawing();
        return;
      }
      if (_cloudSession != null &&
          (_wallSegments.isNotEmpty ||
              _traces.isNotEmpty ||
              _annotations.isNotEmpty)) {
        final bounds = ExportBoundsCalculator.forDocument(
          _document,
          structureVisible: _isLayerVisible(_GraphLayer.structure),
          shapesVisible: _isLayerVisible(_GraphLayer.shapes),
          inspectionsVisible: _isLayerVisible(_GraphLayer.inspections),
          treatmentVisible: _isLayerVisible(_GraphLayer.treatment),
          photosVisible: _isLayerVisible(_GraphLayer.photos),
          traceVisible: _traceLayerVisible,
        );
        final left = _mainToolbarCollapsed ? 0.0 : 120.0;
        final usable = Rect.fromLTWH(
          left,
          72,
          math.max(1, viewportSize.width - left),
          math.max(1, viewportSize.height - 154),
        );
        final scale = math
            .min(
              math.max(1, usable.width - 48) / math.max(bounds.width, 1),
              math.max(1, usable.height - 48) / math.max(bounds.height, 1),
            )
            .clamp(EditorViewport.minScale, 4.0);
        _transformationController.value = Matrix4.identity()
          ..setEntry(0, 0, scale)
          ..setEntry(1, 1, scale)
          ..setEntry(2, 2, scale)
          ..setEntry(0, 3, usable.center.dx - bounds.center.dx * scale)
          ..setEntry(1, 3, usable.center.dy - bounds.center.dy * scale);
        _fittedViewport = _transformationController.value.clone();
        return;
      }
      if (_traceLayerVisible && _traces.isNotEmpty) {
        _fitTraceInViewport(_traces.last, viewportSize: viewportSize);
        return;
      }
      final centered = Matrix4.identity();
      centered.setEntry(0, 3, (viewportSize.width - _canvasSize.width) / 2);
      centered.setEntry(1, 3, (viewportSize.height - _canvasSize.height) / 2);
      _transformationController.value = centered;
    });
  }

  bool _isLayerVisible(_GraphLayer layer) {
    if (layer == _GraphLayer.trace) {
      return _traceLayerVisible;
    }

    return _layerSettings[layer]?.visible ?? true;
  }

  bool _isLayerLocked(_GraphLayer layer) {
    return _layerSettings[layer]?.locked ?? false;
  }

  bool _isAnnotationVisible(GraphAnnotation annotation) {
    return _isLayerVisible(_layerForAnnotation(annotation));
  }

  bool _isAnnotationLocked(GraphAnnotation annotation) {
    return _isLayerLocked(_layerForAnnotation(annotation));
  }

  _GraphLayer _layerForAnnotation(GraphAnnotation annotation) {
    return annotation.kind == GraphAnnotationKind.photo
        ? _GraphLayer.photos
        : annotation.kind == GraphAnnotationKind.marker &&
                isTreatmentMarker(annotation.markerType)
            ? _GraphLayer.treatment
            : annotation.kind == GraphAnnotationKind.marker &&
                    utilityMarkerTypes.contains(annotation.markerType)
                ? _GraphLayer.structure
                : _GraphLayer.inspections;
  }

  _GraphLayer _layerForSelection(_Selection selection) {
    return switch (selection.kind) {
      _SelectionKind.annotation => _layerForAnnotation(
          _annotations[selection.index],
        ),
      _SelectionKind.segment => _GraphLayer.structure,
      _SelectionKind.shape => _isTreatmentShape(_shapes[selection.index])
          ? _GraphLayer.treatment
          : _GraphLayer.structure,
      _SelectionKind.freehand => _GraphLayer.structure,
      _SelectionKind.trace => _GraphLayer.trace,
    };
  }

  bool _isSelectionValid(_Selection selection) {
    final length = switch (selection.kind) {
      _SelectionKind.annotation => _annotations.length,
      _SelectionKind.segment => _wallSegments.length,
      _SelectionKind.shape => _shapes.length,
      _SelectionKind.freehand => _freehandStrokes.length,
      _SelectionKind.trace => _traces.length,
    };
    return selection.index >= 0 && selection.index < length;
  }

  bool _isSelectionEditable(_Selection selection) {
    if (!_isSelectionValid(selection)) return false;
    if (selection.kind == _SelectionKind.shape) {
      if (_isTreatmentShape(_shapes[selection.index])) {
        return !_isLayerLocked(_GraphLayer.treatment);
      }
      return !_isLayerLocked(_GraphLayer.shapes) &&
          !_isLayerLocked(_GraphLayer.structure);
    }
    return !_isLayerLocked(_layerForSelection(selection));
  }

  void _clearObjectInteraction() {
    _selection = null;
    _hoverSelection = null;
    _explicitOverlapSelection = null;
    _explicitOverlapPoint = null;
    _interaction.setSelected(null);
    _interaction.setHovered(null);
    _clearInlineTextEditing();
    _resetPointerGesture();
  }

  bool _isTreatmentShape(GraphShape shape) =>
      shape.preset == GraphDrawingPreset.treatmentArea;

  void _updatePreviewSegment(Offset sceneOffset) {
    final activeStart = _activeWallStart;
    if (activeStart == null ||
        (_selectedTool != CanvasTool.structure &&
            _selectedTool != CanvasTool.wall &&
            _selectedTool != CanvasTool.arrow &&
            _selectedTool != CanvasTool.curve)) {
      if (_previewSegment != null) {
        setState(() {
          _previewSegment = null;
        });
      }
      return;
    }

    final rawPoint = GraphPoint.fromOffset(sceneOffset);
    final endpointSnap = _findNearbyEndpoint(rawPoint);
    final previewEnd = _selectedTool == CanvasTool.structure ||
            _selectedTool == CanvasTool.wall ||
            _selectedTool == CanvasTool.arrow
        ? endpointSnap ?? _snapWallPoint(rawPoint, activeStart)
        : endpointSnap ?? (_snapToGrid ? _snapPointToGrid(rawPoint) : rawPoint);
    final previewSegment =
        _selectedTool == CanvasTool.curve && _pendingCurveControlPoint != null
            ? WallSegment(
                start: activeStart,
                end: previewEnd,
                controlPoint: _pendingCurveControlPoint,
                color: _currentLineColor,
                strokeWidth: _currentLineWidth,
                pattern: _currentLinePattern,
              )
            : WallSegment(
                start: activeStart,
                end: previewEnd,
                color: _currentLineColor,
                strokeWidth: _currentLineWidth,
                pattern: _currentLinePattern,
                hasArrow: _selectedTool == CanvasTool.arrow,
              );

    setState(() {
      _previewSegment = previewSegment;
    });
  }

  void _handleCanvasTap(Offset sceneOffset) {
    if (_selectedTool == CanvasTool.select) {
      _selectObjectAt(sceneOffset);
      return;
    }

    if (_selectedTool == CanvasTool.pan) {
      _showCanvasMessage('Pan selected: drag to move around canvas');
      return;
    }

    if (_selectedTool == CanvasTool.structure) {
      _addStructurePoint(sceneOffset);
      return;
    }

    if (_selectedTool == CanvasTool.wall) {
      _addWallPoint(sceneOffset);
      return;
    }

    if (_selectedTool == CanvasTool.arrow) {
      _addArrowPoint(sceneOffset);
      return;
    }

    if (_selectedTool == CanvasTool.curve) {
      _addCurvePoint(sceneOffset);
      return;
    }

    if (_selectedTool == CanvasTool.text) {
      _handleTextTap(sceneOffset);
      return;
    }

    if (_selectedTool == CanvasTool.callout) {
      _showCanvasMessage('Drag outward to place a Callout Box');
      return;
    }

    _addPlaceholderAnnotation(sceneOffset);
  }

  List<_Selection> _objectsAt(Offset sceneOffset) {
    final point = GraphPoint.fromOffset(sceneOffset);
    final candidates = <_Selection>[];
    for (var i = _annotations.length - 1; i >= 0; i--) {
      final annotation = _annotations[i];
      if (!_isAnnotationVisible(annotation)) continue;
      if (GraphAnnotationsPainter.containsPoint(
        annotation,
        sceneOffset,
        _labels,
        sceneBounds: _sceneBounds,
      )) {
        candidates.add(_Selection.annotation(i));
      }
    }
    for (int? shape = _shapeIndexAt(point);
        shape != null;
        shape = _shapeIndexAt(point, beforeIndex: shape)) {
      candidates.add(_Selection.shape(shape));
    }
    for (int? trace = _traceIndexAt(point);
        trace != null;
        trace = _traceIndexAt(point, beforeIndex: trace)) {
      candidates.add(_Selection.trace(trace));
    }
    return candidates;
  }

  Future<void> _chooseOverlappingObjects(Offset sceneOffset) async {
    final candidates = _objectsAt(sceneOffset);
    if (candidates.length < 2) return;
    final chosen = await showModalBottomSheet<_Selection>(
      context: context,
      builder: (context) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const ListTile(title: Text('Choose object at this point')),
              for (final candidate in candidates)
                ListTile(
                  title: Text(
                    _selectionStatus(candidate).replaceFirst(' selected', ''),
                  ),
                  onTap: () => Navigator.pop(context, candidate),
                ),
            ],
          ),
        ),
      ),
    );
    if (!mounted || chosen == null) return;
    setState(() {
      _selection = chosen;
      _explicitOverlapSelection = chosen;
      _explicitOverlapPoint = sceneOffset;
      _interaction.setSelected(_interactionReference(chosen));
      _canvasStatus = _selectionStatus(chosen);
    });
  }

  Future<void> _showContextMenu(
    Offset globalPosition,
    Offset sceneOffset,
  ) async {
    _selectObjectAt(sceneOffset);
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    if (_selection == null) {
      final choice = await showMenu<int>(
        context: context,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        constraints: const BoxConstraints(minWidth: 210, maxWidth: 250),
        position: RelativeRect.fromRect(
          Rect.fromLTWH(globalPosition.dx, globalPosition.dy, 1, 1),
          Offset.zero & overlay.size,
        ),
        items: const [
          PopupMenuItem<int>(
            value: 0,
            child: ListTile(
              dense: true,
              leading: Icon(Icons.draw_outlined),
              title: Text('Sketch structure'),
              contentPadding: EdgeInsets.zero,
            ),
          ),
          PopupMenuItem<int>(
            value: 1,
            child: ListTile(
              dense: true,
              leading: Icon(Icons.notes_outlined),
              title: Text('Add note'),
              contentPadding: EdgeInsets.zero,
            ),
          ),
          PopupMenuItem<int>(
            value: 2,
            child: ListTile(
              dense: true,
              leading: Icon(Icons.chat_bubble_outline),
              title: Text('Callout box'),
              contentPadding: EdgeInsets.zero,
            ),
          ),
        ],
      );
      if (!mounted || choice == null) return;
      switch (choice) {
        case 0:
          await _selectDrawingPreset(GraphDrawingPreset.mainStructure);
          if (!mounted) return;
          // The first vertex belongs to the world position of this menu.
          if (_sketchFirst) {
            if (_isPresetShapeTool(_selectedTool)) {
              _contextSketchOrigin = sceneOffset;
            } else {
              _handleCanvasTap(sceneOffset);
            }
          }
        case 1:
          _selectTool(CanvasTool.text);
          _handleTextTap(sceneOffset);
        case 2:
          _selectTool(CanvasTool.select);
          _completeCallout(
            GraphPoint.fromOffset(sceneOffset),
            sceneOffset + const Offset(120, -60),
            _CalloutKind.annotation,
          );
      }
      return;
    }
    final selectedAction = await showMenu<_ContextAction>(
      context: context,
      position: RelativeRect.fromRect(
        Rect.fromLTWH(globalPosition.dx, globalPosition.dy, 1, 1),
        Offset.zero & overlay.size,
      ),
      items: const [
        PopupMenuItem(value: _ContextAction.copy, child: Text('Copy')),
        PopupMenuItem(value: _ContextAction.paste, child: Text('Paste')),
        PopupMenuItem(
          value: _ContextAction.duplicate,
          child: Text('Duplicate'),
        ),
        PopupMenuItem(value: _ContextAction.delete, child: Text('Delete')),
        PopupMenuDivider(),
        PopupMenuItem(
          value: _ContextAction.bringForward,
          child: Text('Bring Forward'),
        ),
        PopupMenuItem(
          value: _ContextAction.sendBackward,
          child: Text('Send Backward'),
        ),
        PopupMenuItem(
          value: _ContextAction.bringToFront,
          child: Text('Bring to Front'),
        ),
        PopupMenuItem(
          value: _ContextAction.sendToBack,
          child: Text('Send to Back'),
        ),
        PopupMenuDivider(),
        PopupMenuItem(value: _ContextAction.lock, child: Text('Lock Layer')),
        PopupMenuItem(
          value: _ContextAction.unlock,
          child: Text('Unlock Layer'),
        ),
        PopupMenuItem(value: _ContextAction.group, child: Text('Group')),
        PopupMenuItem(value: _ContextAction.ungroup, child: Text('Ungroup')),
        PopupMenuItem(
          value: _ContextAction.properties,
          child: Text('Properties'),
        ),
      ],
    );

    if (selectedAction == null || !mounted) {
      return;
    }

    _runContextAction(selectedAction);
  }

  void _runContextAction(_ContextAction action) {
    switch (action) {
      case _ContextAction.copy:
        _copySelection();
        return;
      case _ContextAction.paste:
        _pasteClipboard();
        return;
      case _ContextAction.duplicate:
        _duplicateSelection();
        return;
      case _ContextAction.delete:
        _deleteSelection();
        return;
      case _ContextAction.bringForward:
        _reorderSelection(_ReorderDirection.forward);
        return;
      case _ContextAction.sendBackward:
        _reorderSelection(_ReorderDirection.backward);
        return;
      case _ContextAction.bringToFront:
        _reorderSelection(_ReorderDirection.front);
        return;
      case _ContextAction.sendToBack:
        _reorderSelection(_ReorderDirection.back);
        return;
      case _ContextAction.lock:
        _setSelectedLayerLocked(true);
        return;
      case _ContextAction.unlock:
        _setSelectedLayerLocked(false);
        return;
      case _ContextAction.group:
      case _ContextAction.ungroup:
        _showCanvasMessage(
          'Grouping will apply to multi-select in the next pass',
        );
        return;
      case _ContextAction.properties:
        setState(() {
          _setSidePanel(_SidePanelMode.properties);
          _canvasStatus = 'Properties shown';
        });
        return;
    }
  }

  bool _isPresetShapeTool(CanvasTool tool) {
    return switch (tool) {
      CanvasTool.rectangle ||
      CanvasTool.square ||
      CanvasTool.circle ||
      CanvasTool.ellipse ||
      CanvasTool.triangle =>
        true,
      _ => false,
    };
  }

  bool get _canDragStructure =>
      _selectedTool == CanvasTool.structure &&
      _activeWallStart == null &&
      _selectedStructureType.kind == GraphDrawingPresetKind.area;

  void _finishPresetShape(Offset endOffset) {
    final start = _shapeDrawStart ?? endOffset;
    final distance = (endOffset - start).distance;
    if (distance <= _tapMovementLimit) {
      final size = _drawingScale.toCanonical(const Offset(120, 120));
      _addPresetShape(
        Rect.fromCenter(center: endOffset, width: size.dx, height: size.dy),
      );
      return;
    }

    final rect = _rectFromDrag(
      start,
      endOffset,
      forceSquare: _selectedTool == CanvasTool.square ||
          _selectedTool == CanvasTool.circle,
    );

    _addPresetShape(rect);
  }

  Rect _rectFromDrag(Offset start, Offset end, {required bool forceSquare}) {
    final normalized = Rect.fromPoints(start, end);
    if (!forceSquare) {
      return normalized;
    }

    final size = math.max(normalized.width, normalized.height);
    final dx = end.dx >= start.dx ? size : -size;
    final dy = end.dy >= start.dy ? size : -size;
    return Rect.fromPoints(start, Offset(start.dx + dx, start.dy + dy));
  }

  void _addPresetShape(Rect rawRect) {
    if (_isLayerLocked(_GraphLayer.structure) ||
        _isLayerLocked(_GraphLayer.shapes)) {
      _showCanvasMessage('Unlock Structure and Shapes to add shapes');
      return;
    }

    final rect = _normalizeMinimumRect(rawRect);
    final newSegments = _segmentsForPresetShapeTool(_selectedTool, rect);

    if (newSegments.isEmpty) {
      return;
    }

    final startIndex = _wallSegments.length;
    final shape = GraphShape(
      name: _defaultShapeName(_selectedTool),
      segmentIndexes: [
        for (var i = 0; i < newSegments.length; i += 1) startIndex + i,
      ],
      fillColor: _currentShapeFillColor,
      fillOpacity: _currentShapeFillOpacity,
      borderColor: _currentShapeBorderColor,
      borderWidth: _currentShapeBorderWidth,
      pattern: _currentShapePattern,
      closed: true,
      rotationDegrees: 0,
      preset: _selectedDrawingPreset,
      extraProperties: <String, Object?>{'basicShapeKind': _selectedTool.name},
    );

    setState(() {
      _wallSegments = <WallSegment>[..._wallSegments, ...newSegments];
      _shapes = <GraphShape>[..._shapes, shape];
      _selection = _Selection.shape(_shapes.length - 1);
      _undoStack.add(
        _UndoEntry(
          _UndoKind.shapeFinish,
          shapeIndex: _shapes.length - 1,
          addedSegmentCount: newSegments.length,
        ),
      );
      _canvasStatus = '${shape.name} added';
      _interaction.selectTool(CanvasTool.select);
      _interaction.setSelected(_interactionReference(_selection!));
    });
    _classifySketch(_shapes.length - 1);
    if (shape.preset == GraphDrawingPreset.detachedStructure) {
      _nameDetachedStructure(_shapes.length - 1);
    }
  }

  Rect _normalizeMinimumRect(Rect rect) {
    final normalized = Rect.fromLTRB(
      math.min(rect.left, rect.right),
      math.min(rect.top, rect.bottom),
      math.max(rect.left, rect.right),
      math.max(rect.top, rect.bottom),
    );

    return Rect.fromCenter(
      center: normalized.center,
      width: math.max(normalized.width, 48),
      height: math.max(normalized.height, 48),
    );
  }

  String _defaultShapeName(CanvasTool tool) {
    final preset = _selectedDrawingPreset;
    if (preset != null && preset.kind == GraphDrawingPresetKind.area) {
      final samePresetCount =
          _shapes.where((shape) => shape.preset == preset).length;
      return samePresetCount == 0
          ? preset.label
          : '${preset.label} ${samePresetCount + 1}';
    }

    return switch (tool) {
      CanvasTool.rectangle => 'Rectangle ${_shapes.length + 1}',
      CanvasTool.square => 'Square ${_shapes.length + 1}',
      CanvasTool.circle => 'Circle ${_shapes.length + 1}',
      CanvasTool.ellipse => 'Ellipse ${_shapes.length + 1}',
      CanvasTool.triangle => 'Triangle ${_shapes.length + 1}',
      _ => 'Shape ${_shapes.length + 1}',
    };
  }

  List<WallSegment> _segmentsForPresetShapeTool(CanvasTool tool, Rect rect) {
    return switch (tool) {
      CanvasTool.structure ||
      CanvasTool.rectangle ||
      CanvasTool.square =>
        _rectangleSegments(rect),
      CanvasTool.circle || CanvasTool.ellipse => _ellipseSegments(rect),
      CanvasTool.triangle => _triangleSegments(rect),
      _ => <WallSegment>[],
    };
  }

  List<WallSegment> _rectangleSegments(Rect rect) {
    final topLeft = GraphPoint.fromOffset(rect.topLeft);
    final topRight = GraphPoint.fromOffset(rect.topRight);
    final bottomRight = GraphPoint.fromOffset(rect.bottomRight);
    final bottomLeft = GraphPoint.fromOffset(rect.bottomLeft);

    return [
      WallSegment(start: topLeft, end: topRight),
      WallSegment(start: topRight, end: bottomRight),
      WallSegment(start: bottomRight, end: bottomLeft),
      WallSegment(start: bottomLeft, end: topLeft),
    ];
  }

  List<WallSegment> _triangleSegments(Rect rect) {
    final top = GraphPoint.fromOffset(rect.topCenter);
    final bottomRight = GraphPoint.fromOffset(rect.bottomRight);
    final bottomLeft = GraphPoint.fromOffset(rect.bottomLeft);

    return [
      WallSegment(start: top, end: bottomRight),
      WallSegment(start: bottomRight, end: bottomLeft),
      WallSegment(start: bottomLeft, end: top),
    ];
  }

  List<WallSegment> _ellipseSegments(Rect rect) {
    final cx = rect.center.dx;
    final cy = rect.center.dy;
    final rx = rect.width / 2;
    final ry = rect.height / 2;
    const segmentCount = 8;
    const startAngle = -math.pi / 2;
    const step = (math.pi * 2) / segmentCount;
    final controlScale = 1 / math.cos(step / 2);

    return [
      for (var i = 0; i < segmentCount; i += 1)
        WallSegment(
          start: GraphPoint(
            x: cx + (rx * math.cos(startAngle + (step * i))),
            y: cy + (ry * math.sin(startAngle + (step * i))),
          ),
          end: GraphPoint(
            x: cx + (rx * math.cos(startAngle + (step * (i + 1)))),
            y: cy + (ry * math.sin(startAngle + (step * (i + 1)))),
          ),
          controlPoint: GraphPoint(
            x: cx +
                (rx * controlScale * math.cos(startAngle + (step * (i + 0.5)))),
            y: cy +
                (ry * controlScale * math.sin(startAngle + (step * (i + 0.5)))),
          ),
        ),
    ];
  }

  bool _editSelectedObjectText() {
    final selection = _selection;
    if (selection == null) {
      return false;
    }
    if (selection.kind == _SelectionKind.shape) {
      final shape = _shapes[selection.index];
      if (shape.isStructure) {
        return false;
      }
      _editShapeText(selection.index);
      return true;
    }
    if (selection.kind == _SelectionKind.annotation &&
        _annotations[selection.index].kind == GraphAnnotationKind.text) {
      _editTextAnnotation(selection.index);
      return true;
    }
    if (selection.kind == _SelectionKind.annotation &&
        _annotations[selection.index].markerType ==
            GraphMarkerType.treatmentNote) {
      _editTreatmentCallout(selection.index);
      return true;
    }
    return false;
  }

  void _addStructurePoint(Offset canvasOffset) {
    final isTreatmentArea =
        _selectedStructureType == GraphDrawingPreset.treatmentArea;
    if ((isTreatmentArea && _isLayerLocked(_GraphLayer.treatment)) ||
        (!isTreatmentArea &&
            (_isLayerLocked(_GraphLayer.structure) ||
                _isLayerLocked(_GraphLayer.shapes)))) {
      _showCanvasMessage(
        isTreatmentArea
            ? 'Unlock Treatment to draw a treatment area'
            : 'Unlock Building Structure to draw a structure',
      );
      return;
    }

    final tappedPoint = GraphPoint.fromOffset(canvasOffset);
    final activeStart = _activeWallStart;
    final endpointSnap = _findNearbyEndpoint(tappedPoint);
    final nextPoint = endpointSnap ?? _snapWallPoint(tappedPoint, activeStart);

    if (activeStart != null &&
        _activePathStartPoint != null &&
        _activePathStartSegmentIndex != null &&
        _wallSegments.length - _activePathStartSegmentIndex! >= 2 &&
        nextPoint.distanceTo(_activePathStartPoint!) < _minimumWallLength) {
      _finishStructurePath();
      return;
    }

    if (activeStart == null) {
      setState(() {
        _structureStartSnapshot = _EditorSnapshot.capture(this);
        _activeWallStart = nextPoint;
        _activePathStartPoint = nextPoint;
        _activePathStartSegmentIndex = _wallSegments.length;
        _interaction.setDrawingSession(EditorDrawingSession.plottingStructure);
        _canvasStatus = '${_selectedStructureType.label}: first corner placed';
      });
      return;
    }

    if (activeStart.distanceTo(nextPoint) < _minimumWallLength) {
      _showCanvasMessage('Place the next corner farther away');
      return;
    }

    final segment = WallSegment(
      start: activeStart,
      end: nextPoint,
      color: _currentShapeBorderColor,
      strokeWidth: _currentShapeBorderWidth,
      pattern: _currentLinePattern,
    );

    setState(() {
      _wallSegments = <WallSegment>[..._wallSegments, segment];
      _activeWallStart = nextPoint;
      _canvasStatus =
          '${_sketchFirst ? "Sketch" : _selectedStructureType.label}: corner placed - Close Shape, Enter, or double-click';
    });
  }

  void _cancelActiveStructure() {
    final snapshot = _structureStartSnapshot;
    setState(() {
      if (snapshot != null) {
        _applyingHistory = true;
        snapshot.restore(this);
        _applyingHistory = false;
      } else {
        _activeWallStart = null;
        _activePathStartPoint = null;
        _activePathStartSegmentIndex = null;
        _previewSegment = null;
      }
      _structureStartSnapshot = null;
      _interaction.setDrawingSession(EditorDrawingSession.idle);
      _canvasStatus = 'Unfinished structure cancelled';
    });
  }

  void _finishStructurePath() {
    final preset = _selectedStructureType;
    final startIndex = _activePathStartSegmentIndex;
    final pathStart = _activePathStartPoint;
    final pathEnd = _activeWallStart;
    final before = _structureStartSnapshot;
    if (startIndex == null ||
        pathStart == null ||
        pathEnd == null ||
        before == null) {
      _showCanvasMessage(
        preset == GraphDrawingPreset.measurementLine
            ? 'Place two measurement points before finishing'
            : 'Place the first structure point before finishing',
      );
      return;
    }

    final segmentCount = _wallSegments.length - startIndex;
    // Preserve old saved area measurements; new measurements are open paths.
    final isArea = preset.kind == GraphDrawingPresetKind.area &&
        preset != GraphDrawingPreset.measurementLine;
    final closesShape = isArea || preset == GraphDrawingPreset.propertyLine;
    if (segmentCount < (closesShape ? 2 : 1)) {
      _showCanvasMessage(
        isArea
            ? 'A structure needs at least three plotted corners'
            : 'Plot at least two points before finishing',
      );
      return;
    }

    setState(() {
      final segmentIndexes = <int>[
        for (var i = startIndex; i < _wallSegments.length; i += 1) i,
      ];
      if (closesShape && pathEnd.distanceTo(pathStart) > _minimumWallLength) {
        segmentIndexes.add(_wallSegments.length);
        _wallSegments = <WallSegment>[
          ..._wallSegments,
          WallSegment(
            start: pathEnd,
            end: pathStart,
            color: _currentShapeBorderColor,
            strokeWidth: _currentShapeBorderWidth,
            pattern: _currentLinePattern,
          ),
        ];
      }

      final defaults = _drawingDefaultsFor(preset);
      final shape = GraphShape(
        name: _sketchFirst ? 'Area ${_shapes.length + 1}' : preset.label,
        segmentIndexes: segmentIndexes,
        fillColor: isArea ? defaults.fillColor : null,
        fillOpacity: isArea ? defaults.fillOpacity : 0,
        borderColor: defaults.borderColor,
        borderWidth: defaults.borderWidth,
        pattern: isArea ? defaults.pattern : GraphShapePattern.none,
        closed: closesShape,
        rotationDegrees: 0,
        preset: _sketchFirst ? null : preset,
      );
      _shapes = <GraphShape>[..._shapes, shape];
      _selection = _Selection.shape(_shapes.length - 1);
      _interaction.setSelected(_interactionReference(_selection!));
      _undoStack.add(_UndoEntry(_UndoKind.snapshot, previousSnapshot: before));
      _activeWallStart = null;
      _activePathStartPoint = null;
      _activePathStartSegmentIndex = null;
      _previewSegment = null;
      _structureStartSnapshot = null;
      _interaction.setDrawingSession(EditorDrawingSession.idle);
      _canvasStatus = '${preset.label} finished';
      _interaction.selectTool(CanvasTool.select);
    });
    if (_sketchFirst) {
      _classifySketch(_shapes.length - 1);
    } else if (preset == GraphDrawingPreset.detachedStructure) {
      _nameDetachedStructure(_shapes.length - 1);
    }
  }

  Future<void> _nameDetachedStructure(int index) async {
    final name = await _showTextLabelDialog(
      title: 'Name detached structure',
      initialText: _shapes[index].name,
    );
    if (!mounted ||
        name == null ||
        name.trim().isEmpty ||
        index >= _shapes.length) {
      return;
    }
    setState(() {
      final shapes = [..._shapes];
      shapes[index] = shapes[index].copyWith(name: name.trim());
      _shapes = shapes;
    });
    _classifySketch(_shapes.length - 1);
  }

  void _addWallPoint(Offset canvasOffset) {
    if (_isLayerLocked(_GraphLayer.structure)) {
      _showCanvasMessage('Structure layer is locked');
      return;
    }

    final tappedPoint = GraphPoint.fromOffset(canvasOffset);
    final activeStart = _activeWallStart;
    final endpointSnap = _findNearbyEndpoint(tappedPoint);
    final nextPoint = endpointSnap ?? _snapWallPoint(tappedPoint, activeStart);

    if (activeStart == null) {
      setState(() {
        _activeWallStart = nextPoint;
        _activePathStartPoint = nextPoint;
        _activePathStartSegmentIndex = _wallSegments.length;
        _undoStack.add(const _UndoEntry(_UndoKind.wallStart));
        _canvasStatus = endpointSnap == null
            ? 'Wall start set on grid'
            : 'Wall start snapped to endpoint';
      });
      return;
    }

    if (activeStart.distanceTo(nextPoint) < _minimumWallLength) {
      _showCanvasMessage('Tap farther away to create a wall');
      return;
    }

    final segment = WallSegment(
      start: activeStart,
      end: nextPoint,
      color: _currentLineColor,
      strokeWidth: _currentLineWidth,
      pattern: _currentLinePattern,
    );

    setState(() {
      _wallSegments = <WallSegment>[..._wallSegments, segment];
      _activeWallStart = nextPoint;
      _undoStack.add(const _UndoEntry(_UndoKind.wallSegment));
      _canvasStatus = endpointSnap == null
          ? 'Wall added with angle snap: ${segment.measurementLabel}'
          : 'Wall added and snapped: ${segment.measurementLabel}';
    });
  }

  void _startLineDrag(Offset sceneOffset) {
    if (_isLayerLocked(_GraphLayer.structure)) {
      _showCanvasMessage('Structure layer is locked');
      return;
    }

    final point = GraphPoint.fromOffset(sceneOffset);
    final startPoint =
        _findNearbyEndpoint(point) ?? _snapWallPoint(point, null);

    setState(() {
      _draggingLineTool = true;
      _lineDragStartedNewPath = _activeWallStart == null;
      _activeWallStart ??= startPoint;
      _activePathStartPoint ??= _activeWallStart;
      _activePathStartSegmentIndex ??= _wallSegments.length;
      _canvasStatus =
          '${_selectedTool == CanvasTool.arrow ? 'Arrow' : 'Line'} preview';
    });
  }

  void _finishDraggedLine(Offset sceneOffset) {
    final activeStart = _activeWallStart;
    if (activeStart == null) {
      return;
    }

    final rawPoint = GraphPoint.fromOffset(sceneOffset);
    final endpointSnap = _findNearbyEndpoint(rawPoint);
    final nextPoint = endpointSnap ?? _snapWallPoint(rawPoint, activeStart);

    if (activeStart.distanceTo(nextPoint) < _minimumWallLength) {
      _showCanvasMessage('Drag farther to create a line');
      return;
    }

    final isArrow = _selectedTool == CanvasTool.arrow;
    final segment = WallSegment(
      start: activeStart,
      end: nextPoint,
      color: _currentLineColor,
      strokeWidth: _currentLineWidth,
      pattern: _currentLinePattern,
      hasArrow: isArrow,
    );

    setState(() {
      _wallSegments = <WallSegment>[..._wallSegments, segment];
      _previewSegment = null;
      _pendingCurveControlPoint = null;
      _activeWallStart = isArrow ? null : nextPoint;
      _activePathStartPoint = isArrow ? null : _activePathStartPoint;
      _activePathStartSegmentIndex =
          isArrow ? null : _activePathStartSegmentIndex;
      _undoStack.add(const _UndoEntry(_UndoKind.wallSegment));
      _canvasStatus =
          isArrow ? 'Arrow added' : 'Line added: ${segment.measurementLabel}';
    });
  }

  void _addArrowPoint(Offset canvasOffset) {
    if (_isLayerLocked(_GraphLayer.structure)) {
      _showCanvasMessage('Structure layer is locked');
      return;
    }

    final tappedPoint = GraphPoint.fromOffset(canvasOffset);
    final activeStart = _activeWallStart;
    final endpointSnap = _findNearbyEndpoint(tappedPoint);
    final nextPoint = endpointSnap ?? _snapWallPoint(tappedPoint, activeStart);

    if (activeStart == null) {
      setState(() {
        _activeWallStart = nextPoint;
        _activePathStartPoint = nextPoint;
        _activePathStartSegmentIndex = _wallSegments.length;
        _undoStack.add(const _UndoEntry(_UndoKind.wallStart));
        _canvasStatus = 'Arrow start set';
      });
      return;
    }

    if (activeStart.distanceTo(nextPoint) < _minimumWallLength) {
      _showCanvasMessage('Tap farther away to create an arrow');
      return;
    }

    final segment = WallSegment(
      start: activeStart,
      end: nextPoint,
      hasArrow: true,
      color: _currentLineColor,
      strokeWidth: _currentLineWidth,
      pattern: _currentLinePattern,
    );

    setState(() {
      _wallSegments = <WallSegment>[..._wallSegments, segment];
      _activeWallStart = null;
      _activePathStartPoint = null;
      _activePathStartSegmentIndex = null;
      _undoStack.add(const _UndoEntry(_UndoKind.wallSegment));
      _canvasStatus = 'Arrow added';
    });
  }

  Future<void> _addCurvePoint(Offset canvasOffset) async {
    if (_isLayerLocked(_GraphLayer.structure)) {
      _showCanvasMessage('Structure layer is locked');
      return;
    }

    final tappedPoint = GraphPoint.fromOffset(canvasOffset);
    final activeStart = _activeWallStart;
    // Joining a structure is an explicit intent of the sketch curve tool,
    // independent of the legacy global object-snap setting.
    GraphPoint? endpointSnap = _findNearbyEndpoint(tappedPoint);
    if (_sketchFirst && endpointSnap == null) {
      var nearest = _endpointSnapDistance;
      for (final shape in _shapes.where((shape) => shape.closed)) {
        for (final index in shape.segmentIndexes) {
          if (index < 0 || index >= _wallSegments.length) continue;
          for (final endpoint in [
            _wallSegments[index].start,
            _wallSegments[index].end,
          ]) {
            final distance = tappedPoint.distanceTo(endpoint);
            if (distance < nearest) {
              nearest = distance;
              endpointSnap = endpoint;
            }
          }
          final edge = _wallSegments[index];
          if (!edge.isCurve) {
            final projected = projectOntoStraightEdge(tappedPoint, edge);
            final distance = tappedPoint.distanceTo(projected);
            if (distance < nearest) {
              nearest = distance;
              endpointSnap = projected;
            }
          }
        }
      }
    }
    final nextPoint = endpointSnap ??
        (_snapToGrid ? _snapPointToGrid(tappedPoint) : tappedPoint);

    if (activeStart == null) {
      setState(() {
        _activeWallStart = nextPoint;
        _activePathStartPoint = nextPoint;
        _activePathStartSegmentIndex = _wallSegments.length;
        _pendingCurveControlPoint = null;
        _undoStack.add(const _UndoEntry(_UndoKind.wallStart));
        _canvasStatus = endpointSnap == null
            ? 'Curve start set'
            : 'Curve start snapped to endpoint';
      });
      return;
    }

    if (_pendingCurveControlPoint == null) {
      final controlPoint =
          _snapToGrid ? _snapPointToGrid(tappedPoint) : tappedPoint;

      setState(() {
        _pendingCurveControlPoint = controlPoint;
        _canvasStatus = 'Curve bend set: tap the end point';
      });
      return;
    }

    if (activeStart.distanceTo(nextPoint) < _minimumWallLength) {
      _showCanvasMessage('Tap farther away to create a curve');
      return;
    }

    final segment = WallSegment(
      start: activeStart,
      end: nextPoint,
      controlPoint: _pendingCurveControlPoint,
      color: _currentLineColor,
      strokeWidth: _currentLineWidth,
      pattern: _currentLinePattern,
    );

    // A fill follows an existing boundary; never infer a straight closing chord.
    List<WallSegment>? returnBoundary;
    for (final shape in _shapes.where((s) => s.closed)) {
      final edges = shape.segmentIndexes
          .where((i) => i >= 0 && i < _wallSegments.length)
          .map((i) => _wallSegments[i])
          .toList();
      returnBoundary = structureBoundaryBetween(edges, nextPoint, activeStart);
      if (returnBoundary != null && returnBoundary.isNotEmpty) break;
    }
    var fillBetween = false;
    if (returnBoundary != null) {
      final choice = await showDialog<String>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Fill between shapes?'),
          content: const Text(
            'The curve joins an existing structure. Fill the enclosed area along its boundary? Undo restores the previous drawing.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, 'line'),
              child: const Text('Keep line'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, 'fill'),
              child: const Text('Fill area'),
            ),
          ],
        ),
      );
      if (!mounted || choice == null) return;
      fillBetween = choice == 'fill';
    }
    final before = _EditorSnapshot.capture(this);

    setState(() {
      final firstIndex = _wallSegments.length;
      _wallSegments = <WallSegment>[..._wallSegments, segment];
      _activeWallStart = nextPoint;
      _pendingCurveControlPoint = null;
      _undoStack.add(const _UndoEntry(_UndoKind.wallSegment));
      if (fillBetween) {
        _wallSegments = [..._wallSegments, ...returnBoundary!];
        _shapes = [
          ..._shapes,
          GraphShape(
            name: 'Filled area',
            segmentIndexes: [
              for (var i = firstIndex; i < _wallSegments.length; i++) i,
            ],
            fillColor: _currentShapeFillColor,
            fillOpacity: _currentShapeFillOpacity,
            borderColor: _currentShapeBorderColor,
            borderWidth: _currentShapeBorderWidth,
            pattern: _currentShapePattern,
            closed: true,
            rotationDegrees: 0,
            extraProperties: const {'sourceTool': 'curveFill'},
          ),
        ];
        _undoStack.removeLast();
        _undoStack.add(
          _UndoEntry(_UndoKind.snapshot, previousSnapshot: before),
        );
        _activeWallStart = null;
        _activePathStartPoint = null;
        _activePathStartSegmentIndex = null;
      }
      _canvasStatus = 'Curve added: ${segment.measurementLabel}';
    });
    if (fillBetween) _classifySketch(_shapes.length - 1);
  }

  void _startFreehandStroke(Offset sceneOffset) {
    if (_isLayerLocked(_GraphLayer.structure)) {
      _showCanvasMessage('Structure layer is locked');
      return;
    }

    setState(() {
      _draftFreehandPoints = [GraphPoint.fromOffset(sceneOffset)];
      _canvasStatus = 'Sketching freehand';
    });
  }

  void _appendFreehandPoint(Offset sceneOffset) {
    final point = GraphPoint.fromOffset(sceneOffset);
    if (_draftFreehandPoints.isNotEmpty &&
        _draftFreehandPoints.last.distanceTo(point) < 4) {
      return;
    }

    setState(() {
      _draftFreehandPoints = <GraphPoint>[..._draftFreehandPoints, point];
    });
  }

  void _finishFreehandStroke() {
    if (_draftFreehandPoints.length < 2) {
      setState(() {
        _draftFreehandPoints = <GraphPoint>[];
        _canvasStatus = 'Freehand stroke cancelled';
      });
      return;
    }

    final stroke = FreehandStroke(
      points: _draftFreehandPoints,
      color: _defaultFreehandColor,
      strokeWidth: _defaultFreehandWidth,
      opacity: _defaultFreehandOpacity,
    );

    setState(() {
      _freehandStrokes = <FreehandStroke>[..._freehandStrokes, stroke];
      _draftFreehandPoints = <GraphPoint>[];
      _undoStack.add(const _UndoEntry(_UndoKind.freehand));
      _selection = _Selection.freehand(_freehandStrokes.length - 1);
      _canvasStatus = 'Freehand stroke added';
    });
  }

  GraphPoint _snapWallPoint(GraphPoint point, GraphPoint? activeStart) {
    final gridPoint = _snapToGrid ? _snapPointToGrid(point) : point;

    if (activeStart == null || !_snapToObjects) {
      return gridPoint;
    }

    return _snapPointToAngle(activeStart, gridPoint);
  }

  GraphPoint _snapPointToGrid(GraphPoint point) {
    return GraphPoint(
      x: (point.x / _gridSnapSize).round() * _gridSnapSize,
      y: (point.y / _gridSnapSize).round() * _gridSnapSize,
    );
  }

  GraphPoint _snapPointToAngle(GraphPoint start, GraphPoint rawEnd) {
    final dx = rawEnd.x - start.x;
    final dy = rawEnd.y - start.y;
    final absDx = dx.abs();
    final absDy = dy.abs();
    final longestDelta = math.max(absDx, absDy);

    if (longestDelta < _minimumWallLength) {
      return rawEnd;
    }

    final angle = math.atan2(dy, dx);
    const snapStep = math.pi / 4;
    final snappedAngle = (angle / snapStep).round() * snapStep;
    final angleDifference = _smallestAngleDifference(angle, snappedAngle);

    if (angleDifference > _angleSnapToleranceRadians) {
      return rawEnd;
    }

    final sector = (snappedAngle / snapStep).round() % 8;

    switch (sector) {
      case 0:
        return GraphPoint(x: start.x + absDx, y: start.y);
      case 1:
        return GraphPoint(x: start.x + longestDelta, y: start.y + longestDelta);
      case 2:
        return GraphPoint(x: start.x, y: start.y + absDy);
      case 3:
        return GraphPoint(x: start.x - longestDelta, y: start.y + longestDelta);
      case 4:
        return GraphPoint(x: start.x - absDx, y: start.y);
      case 5:
        return GraphPoint(x: start.x - longestDelta, y: start.y - longestDelta);
      case 6:
        return GraphPoint(x: start.x, y: start.y - absDy);
      case 7:
        return GraphPoint(x: start.x + longestDelta, y: start.y - longestDelta);
    }

    return rawEnd;
  }

  double _smallestAngleDifference(double a, double b) {
    final difference = (a - b).abs() % (math.pi * 2);
    return difference > math.pi ? (math.pi * 2) - difference : difference;
  }

  GraphPoint? _findNearbyEndpoint(GraphPoint point) {
    if (!_snapToObjects) {
      return null;
    }

    GraphPoint? nearestEndpoint;
    var nearestDistance = _endpointSnapDistance;

    for (final endpoint in _existingEndpoints) {
      final distance = point.distanceTo(endpoint);

      if (distance < nearestDistance) {
        nearestDistance = distance;
        nearestEndpoint = endpoint;
      }
    }

    return nearestEndpoint;
  }

  Iterable<GraphPoint> get _existingEndpoints sync* {
    for (final segment in _wallSegments) {
      yield segment.start;
      yield segment.end;
    }
  }

  Set<int> get _shapeSegmentIndexSet {
    return {
      for (final shape in _shapes)
        for (final index in shape.segmentIndexes)
          if (index >= 0 && index < _wallSegments.length) index,
    };
  }

  bool _selectExistingObjectAt(Offset canvasOffset) {
    final point = GraphPoint.fromOffset(canvasOffset);
    final selection = _selectionAt(point);
    if (selection == null) {
      return false;
    }

    setState(() {
      _selection = selection;
      _interaction.setSelected(_interactionReference(selection));
      _canvasStatus = _selectionStatus(selection);
    });
    return true;
  }

  void _selectObjectAt(Offset canvasOffset) {
    if (_selectExistingObjectAt(canvasOffset)) {
      return;
    }

    setState(() {
      _selection = null;
      _interaction.setSelected(null);
      _canvasStatus = 'Selection cleared';
    });
  }

  String _selectionStatus(_Selection selection) => switch (selection.kind) {
        _SelectionKind.annotation =>
          '${_annotations[selection.index].label} selected',
        _SelectionKind.shape => '${_shapes[selection.index].name} selected',
        _SelectionKind.freehand => 'Freehand stroke selected',
        _SelectionKind.segment => 'Line or arrow selected',
        _SelectionKind.trace => '${_traces[selection.index].label} selected',
      };

  EditorObjectReference _interactionReference(_Selection selection) =>
      EditorObjectReference(
          switch (selection.kind) {
            _SelectionKind.annotation => EditorObjectKind.annotation,
            _SelectionKind.shape => EditorObjectKind.shape,
            _SelectionKind.freehand => EditorObjectKind.freehand,
            _SelectionKind.segment => EditorObjectKind.segment,
            _SelectionKind.trace => EditorObjectKind.trace,
          },
          selection.index);

  _Selection? _overlapChoiceAt(GraphPoint point) {
    final choice = _explicitOverlapSelection;
    final origin = _explicitOverlapPoint;
    if (choice == null ||
        origin == null ||
        _selection != choice ||
        (point.offset - origin).distance * _labels.zoom > _tapMovementLimit) {
      return null;
    }
    return _objectsAt(point.offset).contains(choice) ? choice : null;
  }

  _Selection? _selectionAt(GraphPoint point) {
    final choice = _overlapChoiceAt(point);
    if (choice != null) return choice;
    final annotationIndex = _nearestAnnotationIndex(point);
    if (annotationIndex != null) {
      return _Selection.annotation(annotationIndex);
    }

    final shapeIndex = _shapeIndexAt(point);
    if (shapeIndex != null) {
      return _Selection.shape(shapeIndex);
    }

    final traceIndex = _traceIndexAt(point);
    if (traceIndex != null) {
      return _Selection.trace(traceIndex);
    }

    final freehandIndex = _nearestFreehandIndex(point);
    if (freehandIndex != null) {
      return _Selection.freehand(freehandIndex);
    }

    final segmentIndex = _nearestSegmentIndex(point);
    return segmentIndex == null ? null : _Selection.segment(segmentIndex);
  }

  int? _traceIndexAt(GraphPoint point, {int? beforeIndex}) {
    if (!_traceLayerVisible) return null;
    for (var i = (beforeIndex ?? _traces.length) - 1; i >= 0; i -= 1) {
      final trace = _traces[i];
      if (trace.canvasPoints.isEmpty) continue;
      for (final vertex in trace.canvasPoints) {
        if (vertex.distanceTo(point) <= _handleHitDistance) return i;
      }
      for (var p = 1; p < trace.canvasPoints.length; p += 1) {
        if (_distanceToLinePoints(
              point,
              trace.canvasPoints[p - 1],
              trace.canvasPoints[p],
            ) <=
            _objectHitDistance) {
          return i;
        }
      }
      if (trace.closed && trace.canvasPoints.length > 2) {
        if (_distanceToLinePoints(
              point,
              trace.canvasPoints.last,
              trace.canvasPoints.first,
            ) <=
            _objectHitDistance) {
          return i;
        }
        final path = Path()
          ..moveTo(trace.canvasPoints.first.x, trace.canvasPoints.first.y);
        for (final vertex in trace.canvasPoints.skip(1)) {
          path.lineTo(vertex.x, vertex.y);
        }
        path.close();
        if (path.contains(point.offset)) return i;
      }
    }
    return null;
  }

  int? _nearestAnnotationIndex(GraphPoint point) {
    for (var i = _annotations.length - 1; i >= 0; i -= 1) {
      if (!_isAnnotationVisible(_annotations[i])) {
        continue;
      }

      if (CalloutGeometry.tip(_annotations[i]) != null &&
          (CalloutGeometry.box(
                _annotations[i],
              ).inflate(10).contains(point.offset) ||
              (CalloutGeometry.tip(_annotations[i])! - point.offset).distance <
                  14)) {
        return i;
      }
      if (GraphAnnotationsPainter.containsPoint(
        _annotations[i],
        point.offset,
        _labels,
        sceneBounds: _sceneBounds,
      )) {
        return i;
      }
    }

    return null;
  }

  int? _nearestSegmentIndex(GraphPoint point) {
    if (!_isLayerVisible(_GraphLayer.structure)) {
      return null;
    }

    final shapeSegmentIndexes = _shapeSegmentIndexSet;
    final draftStart =
        _interaction.drawingSession == EditorDrawingSession.plottingStructure
            ? _activePathStartSegmentIndex
            : null;

    for (var i = _wallSegments.length - 1; i >= 0; i -= 1) {
      if (shapeSegmentIndexes.contains(i) ||
          (draftStart != null && i >= draftStart)) {
        continue;
      }

      final segment = _wallSegments[i];
      final distance = _distanceToSegment(point, segment);

      if (distance <=
          math.max(_objectHitDistance, (segment.strokeWidth / 2) + 7)) {
        return i;
      }
    }

    return null;
  }

  double _distanceToSegment(GraphPoint point, WallSegment segment) =>
      CurveMeasurements.distanceTo(segment, point.offset);

  int? _nearestFreehandIndex(GraphPoint point) {
    if (!_isLayerVisible(_GraphLayer.structure)) {
      return null;
    }

    for (var i = _freehandStrokes.length - 1; i >= 0; i -= 1) {
      final stroke = _freehandStrokes[i];
      for (var p = 1; p < stroke.points.length; p += 1) {
        final distance = _distanceToLinePoints(
          point,
          stroke.points[p - 1],
          stroke.points[p],
        );
        if (distance <=
            math.max(_objectHitDistance, (stroke.strokeWidth / 2) + 7)) {
          return i;
        }
      }
    }

    return null;
  }

  double _distanceToLinePoints(
    GraphPoint point,
    GraphPoint start,
    GraphPoint end,
  ) {
    return _distanceToSegment(point, WallSegment(start: start, end: end));
  }

  int? _shapeIndexAt(GraphPoint point, {int? beforeIndex}) {
    if (!_isLayerVisible(_GraphLayer.shapes) &&
        !_isLayerVisible(_GraphLayer.treatment)) {
      return null;
    }

    for (var i = (beforeIndex ?? _shapes.length) - 1; i >= 0; i -= 1) {
      final shape = _shapes[i];
      final visible = _isTreatmentShape(shape)
          ? _isLayerVisible(_GraphLayer.treatment)
          : _isLayerVisible(_GraphLayer.structure) &&
              _isLayerVisible(_GraphLayer.shapes);
      if (!visible) continue;
      final path = _shapePath(shape);
      if (path == null) {
        continue;
      }

      final hasVisibleFill =
          shape.closed && shape.fillColor != null && shape.fillOpacity > 0.01;
      final containsPoint = hasVisibleFill && path.contains(point.offset);
      final nearEdge = shape.segmentIndexes.any((segmentIndex) {
        if (segmentIndex < 0 || segmentIndex >= _wallSegments.length) {
          return false;
        }
        return _distanceToSegment(point, _wallSegments[segmentIndex]) <=
            math.max(_objectHitDistance, (shape.borderWidth / 2) + 7);
      });
      if (containsPoint || nearEdge) {
        return i;
      }
    }

    return null;
  }

  Rect? _shapeBounds(GraphShape shape) {
    final path = _shapePath(shape);
    if (path == null) {
      return null;
    }

    return path.getBounds();
  }

  Path? _shapePath(GraphShape shape) {
    final shapeSegments = <WallSegment>[];

    for (final index in shape.segmentIndexes) {
      if (index < 0 || index >= _wallSegments.length) {
        continue;
      }

      shapeSegments.add(_wallSegments[index]);
    }

    if (shapeSegments.isEmpty) {
      return null;
    }

    final path = Path()
      ..moveTo(shapeSegments.first.start.x, shapeSegments.first.start.y);

    for (final segment in shapeSegments) {
      final controlPoint = segment.controlPoint;
      if (controlPoint == null) {
        path.lineTo(segment.end.x, segment.end.y);
      } else {
        path.quadraticBezierTo(
          controlPoint.x,
          controlPoint.y,
          segment.end.x,
          segment.end.y,
        );
      }
    }

    if (shape.closed) {
      path.close();
    }

    return path;
  }

  void _startDragForSelection(
    _Selection selection,
    GraphPoint point, {
    bool allowHandles = true,
  }) {
    final target = _dragTargetForSelection(
      selection,
      point,
      allowHandles: allowHandles,
    );
    if (target == null) {
      return;
    }

    _activeDragTarget = target;
    _dragOriginalWallSegments = <WallSegment>[..._wallSegments];
    _dragOriginalAnnotations = <GraphAnnotation>[..._annotations];
    _dragOriginalShapes = <GraphShape>[..._shapes];
    _dragOriginalFreehandStrokes = <FreehandStroke>[..._freehandStrokes];
    _dragOriginalTraces = <TraceGeometry>[..._traces];
    _dragOriginalActiveWallStart = _activeWallStart;
    _dragOriginalActivePathStartPoint = _activePathStartPoint;
    _dragOriginalActivePathStartSegmentIndex = _activePathStartSegmentIndex;
    _dragMoved = false;
    _interaction.setDrawingSession(EditorDrawingSession.movingObject);
  }

  _DragTarget? _dragTargetForSelection(
    _Selection selection,
    GraphPoint point, {
    bool allowHandles = true,
  }) {
    if (!_isSelectionEditable(selection)) {
      return null;
    }

    if (selection.kind == _SelectionKind.annotation) {
      final a = _annotations[selection.index];
      final tip = CalloutGeometry.tip(a);
      if (tip != null) {
        final box = CalloutGeometry.box(a);
        final tolerance =
            14 / _transformationController.value.getMaxScaleOnAxis();
        final corners = [
          box.topLeft,
          box.topRight,
          box.bottomLeft,
          box.bottomRight,
        ];
        final handle = corners.indexWhere(
          (c) => (c - point.offset).distance <= tolerance,
        );
        return _DragTarget._(
          kind: (tip - point.offset).distance <= tolerance
              ? _DragKind.calloutTip
              : handle >= 0
                  ? _DragKind.calloutResize
                  : _DragKind.annotation,
          distance: 0,
          annotationIndex: selection.index,
          originalPoint: point,
          originalBounds: box,
          resizeHandleIndex: handle,
          selection: selection,
        );
      }
    }
    return switch (selection.kind) {
      _SelectionKind.annotation => _DragTarget.annotation(
          annotationIndex: selection.index,
          distance: _annotations[selection.index].point.distanceTo(point),
          originalPoint: point,
        ),
      _SelectionKind.shape => (allowHandles
              ? _nearestShapeVertexTarget(selection.index, point) ??
                  _nearestShapeResizeTarget(selection.index, point) ??
                  _nearestShapeRotationTarget(selection.index, point)
              : null) ??
          _DragTarget.shape(
            shapeIndex: selection.index,
            distance: 0,
            originalPoint: point,
          ),
      _SelectionKind.freehand => _DragTarget.freehand(
          freehandIndex: selection.index,
          distance: 0,
          originalPoint: point,
        ),
      _SelectionKind.segment => (allowHandles
              ? _nearestEndpointTarget(
                  point,
                  hitDistance: math.min(
                    _handleHitDistance,
                    (_wallSegments[selection.index].end.offset -
                                _wallSegments[selection.index].start.offset)
                            .distance /
                        4,
                  ),
                )
              : null) ??
          _DragTarget.segment(
            segmentIndex: selection.index,
            distance: _distanceToSegment(
              point,
              _wallSegments[selection.index],
            ),
            originalPoint: point,
          ),
      _SelectionKind.trace => (allowHandles
              ? _nearestTraceVertexTarget(selection.index, point) ??
                  _nearestTraceRotationTarget(selection.index, point)
              : null) ??
          _DragTarget.traceMove(
            traceIndex: selection.index,
            originalPoint: point,
          ),
    };
  }

  // Preserve a body region when screen-sized targets crowd a small object.
  // Initial selection always moves; only previously visible handles edit.
  double _handleDistanceForBounds(Rect? bounds) {
    if (bounds == null) return _handleHitDistance;
    // Axis-aligned paths have no area: use endpoint spacing on their usable
    // axis, retaining a center region. Coincident points have no body to reserve.
    final spacing =
        bounds.shortestSide > 0 ? bounds.shortestSide : bounds.longestSide;
    return spacing > 0
        ? math.min(_handleHitDistance, spacing / 4)
        : _handleHitDistance;
  }

  _DragTarget? _nearestTraceVertexTarget(int traceIndex, GraphPoint point) {
    if (traceIndex < 0 || traceIndex >= _traces.length) return null;
    final trace = _traces[traceIndex];
    var nearestDistance = _handleDistanceForBounds(
      TraceGeometryPainter.canvasBounds(trace),
    );
    int? nearestVertexIndex;
    for (var i = 0; i < trace.canvasPoints.length; i += 1) {
      final distance = trace.canvasPoints[i].distanceTo(point);
      if (distance < nearestDistance) {
        nearestDistance = distance;
        nearestVertexIndex = i;
      }
    }
    if (nearestVertexIndex == null) return null;
    return _DragTarget.traceVertex(
      traceIndex: traceIndex,
      traceVertexIndex: nearestVertexIndex,
      originalPoint: trace.canvasPoints[nearestVertexIndex],
      distance: nearestDistance,
    );
  }

  _DragTarget? _nearestTraceRotationTarget(int traceIndex, GraphPoint point) {
    if (traceIndex < 0 || traceIndex >= _traces.length) return null;
    final trace = _traces[traceIndex];
    final displayScale = _traceDisplayScale;
    final handleCenter = TraceGeometryPainter.rotationHandleCenter(
      trace,
      displayScale: displayScale,
    );
    final bounds = TraceGeometryPainter.canvasBounds(trace);
    if (handleCenter == null || bounds == null) return null;
    final distance = (point.offset - handleCenter).distance;
    if (distance > _handleHitDistance) return null;
    return _DragTarget.traceRotation(
      traceIndex: traceIndex,
      distance: distance,
      originalPoint: point,
      traceCenter: GraphPoint.fromOffset(bounds.center),
      initialAngleRadians: math.atan2(
        point.y - bounds.center.dy,
        point.x - bounds.center.dx,
      ),
    );
  }

  _DragTarget? _nearestShapeVertexTarget(
    int selectedShapeIndex,
    GraphPoint point,
  ) {
    if (selectedShapeIndex < 0 || selectedShapeIndex >= _shapes.length) {
      return null;
    }
    final shape = _shapes[selectedShapeIndex];
    if (!_shapeSupportsVertexEditing(shape) || !_shapeCanBeEdited(shape)) {
      return null;
    }

    GraphPoint? nearest;
    var nearestDistance = _handleDistanceForBounds(_shapeBounds(shape));
    for (final segmentIndex in _uniqueShapeSegmentIndexes(shape)) {
      if (segmentIndex < 0 || segmentIndex >= _wallSegments.length) continue;
      final segment = _wallSegments[segmentIndex];
      for (final candidate in [segment.start, segment.end]) {
        final distance = candidate.distanceTo(point);
        if (distance < nearestDistance) {
          nearest = candidate;
          nearestDistance = distance;
        }
      }
    }
    if (nearest == null) return null;

    final refs = <_SegmentEndpointRef>[];
    for (final segmentIndex in _uniqueShapeSegmentIndexes(shape)) {
      if (segmentIndex < 0 || segmentIndex >= _wallSegments.length) continue;
      final segment = _wallSegments[segmentIndex];
      if (_pointMatches(segment.start, nearest)) {
        refs.add(
          _SegmentEndpointRef(segmentIndex: segmentIndex, isStart: true),
        );
      }
      if (_pointMatches(segment.end, nearest)) {
        refs.add(
          _SegmentEndpointRef(segmentIndex: segmentIndex, isStart: false),
        );
      }
    }
    return _DragTarget.wallEndpoint(
      endpointRefs: refs,
      movesActiveWallStart: false,
      movesActivePathStart: false,
      originalPoint: nearest,
      distance: nearestDistance,
    );
  }

  _DragTarget? _nearestShapeResizeTarget(
    int selectedShapeIndex,
    GraphPoint point,
  ) {
    if (selectedShapeIndex < 0 || selectedShapeIndex >= _shapes.length) {
      return null;
    }
    if (!_shapeCanBeEdited(_shapes[selectedShapeIndex])) return null;

    final bounds = _shapeBounds(_shapes[selectedShapeIndex]);
    if (bounds == null) {
      return null;
    }

    final handles = [
      bounds.topLeft,
      bounds.topRight,
      bounds.bottomRight,
      bounds.bottomLeft,
    ];
    final segments = _uniqueShapeSegmentIndexes(
      _shapes[selectedShapeIndex],
    ).map((i) => _wallSegments[i]).toList();
    if (RectangleGeometry.isRectangle(segments)) {
      handles.addAll(segments.map((s) => (s.start.offset + s.end.offset) / 2));
    }

    for (var i = 0; i < handles.length; i += 1) {
      final distance = (point.offset - handles[i]).distance;
      if (distance <= _handleDistanceForBounds(bounds)) {
        return _DragTarget.shapeResize(
          shapeIndex: selectedShapeIndex,
          distance: distance,
          originalPoint: point,
          originalBounds: bounds,
          resizeHandleIndex: i,
        );
      }
    }

    return null;
  }

  _DragTarget? _nearestShapeRotationTarget(
    int selectedShapeIndex,
    GraphPoint point,
  ) {
    if (selectedShapeIndex < 0 || selectedShapeIndex >= _shapes.length) {
      return null;
    }
    if (!_shapeCanBeEdited(_shapes[selectedShapeIndex])) return null;

    final bounds = _shapeBounds(_shapes[selectedShapeIndex]);
    if (bounds == null) {
      return null;
    }

    final handleCenter = bounds.topCenter - Offset(0, 28 / _labels.zoom);
    final distance = (point.offset - handleCenter).distance;
    if (distance > _handleHitDistance) {
      return null;
    }

    return _DragTarget.shapeRotation(
      shapeIndex: selectedShapeIndex,
      distance: distance,
      originalPoint: point,
      shapeCenter: GraphPoint.fromOffset(bounds.center),
      initialAngleRadians: math.atan2(
        point.y - bounds.center.dy,
        point.x - bounds.center.dx,
      ),
      originalRotationDegrees: _shapes[selectedShapeIndex].rotationDegrees,
    );
  }

  bool _shapeCanBeEdited(GraphShape shape) {
    if (_isTreatmentShape(shape)) {
      return _isLayerVisible(_GraphLayer.treatment) &&
          !_isLayerLocked(_GraphLayer.treatment);
    }
    return _isLayerVisible(_GraphLayer.structure) &&
        _isLayerVisible(_GraphLayer.shapes) &&
        !_isLayerLocked(_GraphLayer.structure) &&
        !_isLayerLocked(_GraphLayer.shapes);
  }

  bool _shapeSupportsVertexEditing(GraphShape shape) {
    if (!shape.isStructure) return false;
    final kind = shape.extraProperties['basicShapeKind']?.toString();
    if (kind == CanvasTool.circle.name || kind == CanvasTool.ellipse.name) {
      return false;
    }
    final legacyName = shape.name.toLowerCase();
    return !legacyName.startsWith('circle') &&
        !legacyName.startsWith('ellipse');
  }

  _DragTarget? _nearestEndpointTarget(GraphPoint point, {double? hitDistance}) {
    if (!_isLayerVisible(_GraphLayer.structure)) {
      return null;
    }

    GraphPoint? nearestPoint;
    var nearestDistance = hitDistance ?? _handleHitDistance;

    for (final endpoint in _allMoveableEndpoints) {
      final distance = endpoint.distanceTo(point);

      if (distance < nearestDistance) {
        nearestDistance = distance;
        nearestPoint = endpoint;
      }
    }

    if (nearestPoint == null) {
      return null;
    }

    return _DragTarget.wallEndpoint(
      endpointRefs: _endpointRefsForPoint(nearestPoint),
      movesActiveWallStart: _pointMatches(_activeWallStart, nearestPoint),
      movesActivePathStart: _pointMatches(_activePathStartPoint, nearestPoint),
      originalPoint: nearestPoint,
      distance: nearestDistance,
    );
  }

  Iterable<GraphPoint> get _allMoveableEndpoints sync* {
    final shapeSegmentIndexes = _shapeSegmentIndexSet;

    for (var i = 0; i < _wallSegments.length; i += 1) {
      if (shapeSegmentIndexes.contains(i)) {
        continue;
      }

      final segment = _wallSegments[i];
      yield segment.start;
      yield segment.end;
    }

    final activeWallStart = _activeWallStart;
    if (activeWallStart != null) {
      yield activeWallStart;
    }
  }

  List<_SegmentEndpointRef> _endpointRefsForPoint(GraphPoint point) {
    final refs = <_SegmentEndpointRef>[];
    final shapeSegmentIndexes = _shapeSegmentIndexSet;

    for (var i = 0; i < _wallSegments.length; i += 1) {
      if (shapeSegmentIndexes.contains(i)) {
        continue;
      }

      final segment = _wallSegments[i];

      if (_pointMatches(segment.start, point)) {
        refs.add(_SegmentEndpointRef(segmentIndex: i, isStart: true));
      }

      if (_pointMatches(segment.end, point)) {
        refs.add(_SegmentEndpointRef(segmentIndex: i, isStart: false));
      }
    }

    return refs;
  }

  bool _pointMatches(GraphPoint? a, GraphPoint b) {
    return a != null && a.distanceTo(b) <= 0.5;
  }

  void _moveActiveTarget(GraphPoint point) {
    final target = _activeDragTarget;
    if (target == null) {
      return;
    }

    switch (target.kind) {
      case _DragKind.calloutTip:
      case _DragKind.calloutResize:
        _moveCalloutHandle(target, point);
        return;
      case _DragKind.annotation:
        _moveAnnotation(target, point);
        return;
      case _DragKind.wallEndpoint:
        _moveWallEndpoint(
          target,
          _snapToGrid ? _snapPointToGrid(point) : point,
        );
        return;
      case _DragKind.shape:
        _moveShape(target, point);
        return;
      case _DragKind.shapeResize:
        _resizeShape(target, point);
        return;
      case _DragKind.shapeRotation:
        _rotateShape(target, point);
        return;
      case _DragKind.freehand:
        _moveFreehand(target, point);
        return;
      case _DragKind.segment:
        _moveSegment(target, point);
        return;
      case _DragKind.traceVertex:
        _moveTraceVertex(target, point);
        return;
      case _DragKind.traceMove:
        _moveTrace(target, point);
        return;
      case _DragKind.traceRotation:
        _rotateTrace(target, point);
        return;
    }
  }

  void _moveTraceVertex(_DragTarget target, GraphPoint point) {
    final traceIndex = target.traceIndex;
    final vertexIndex = target.traceVertexIndex;
    final originalPoint = target.originalPoint;
    final sourceTraces = _dragOriginalTraces ?? _traces;
    if (traceIndex == null ||
        vertexIndex == null ||
        originalPoint == null ||
        traceIndex < 0 ||
        traceIndex >= sourceTraces.length) {
      return;
    }
    final sourceTrace = sourceTraces[traceIndex];
    if (vertexIndex < 0 ||
        vertexIndex >= sourceTrace.canvasPoints.length ||
        vertexIndex >= sourceTrace.geoPoints.length) {
      return;
    }
    final metersPerCanvasUnit = sourceTrace.metersPerCanvasUnit;
    if (metersPerCanvasUnit == null || metersPerCanvasUnit <= 0) return;
    final canvasDelta = point.offset - originalPoint.offset;
    final nextCanvasPoints = <GraphPoint>[...sourceTrace.canvasPoints];
    final nextGeoPoints = <GeoPoint>[...sourceTrace.geoPoints];
    nextCanvasPoints[vertexIndex] = point;
    nextGeoPoints[vertexIndex] =
        TraceProjectionService.moveGeoPointByCanvasDelta(
          point: sourceTrace.geoPoints[vertexIndex],
          canvasDelta: canvasDelta,
          metersPerCanvasUnit: metersPerCanvasUnit,
        );
    final nextTraces = <TraceGeometry>[..._traces];
    final changedTrace = sourceTrace.copyWith(
      canvasPoints: nextCanvasPoints,
      geoPoints: nextGeoPoints,
    );
    if (sourceTrace.exclusions.isNotEmpty &&
        TraceAreaService.validate(changedTrace) != null) {
      return;
    }
    nextTraces[traceIndex] = changedTrace;
    setState(() {
      _document.replaceTraces(nextTraces);
      _dragMoved = true;
    });
  }

  void _moveTrace(_DragTarget target, GraphPoint point) {
    final traceIndex = target.traceIndex;
    final originalPoint = target.originalPoint;
    final sourceTraces = _dragOriginalTraces ?? _traces;
    if (traceIndex == null ||
        originalPoint == null ||
        traceIndex < 0 ||
        traceIndex >= sourceTraces.length) {
      return;
    }
    final sourceTrace = sourceTraces[traceIndex];
    final delta = point.offset - originalPoint.offset;
    final metersPerCanvasUnit = sourceTrace.metersPerCanvasUnit;
    final nextGeoPoints =
        metersPerCanvasUnit == null || metersPerCanvasUnit <= 0
        ? sourceTrace.geoPoints
        : [
            for (final geoPoint in sourceTrace.geoPoints)
              TraceProjectionService.moveGeoPointByCanvasDelta(
                point: geoPoint,
                canvasDelta: delta,
                metersPerCanvasUnit: metersPerCanvasUnit,
              ),
          ];
    final nextTraces = <TraceGeometry>[..._traces];
    nextTraces[traceIndex] = sourceTrace
        .transformCanvas((p) => GraphPoint.fromOffset(p.offset + delta))
        .copyWith(
          geoPoints: nextGeoPoints,
          exclusions: [
            for (final e in sourceTrace.exclusions)
              e
                  .transformCanvas(
                    (p) => GraphPoint.fromOffset(p.offset + delta),
                  )
                  .copyWith(
                    geoPoints: metersPerCanvasUnit == null
                        ? e.geoPoints
                        : [
                            for (final p in e.geoPoints)
                              TraceProjectionService.moveGeoPointByCanvasDelta(
                                point: p,
                                canvasDelta: delta,
                                metersPerCanvasUnit: metersPerCanvasUnit,
                              ),
                          ],
                  ),
          ],
        );
    setState(() {
      _document.replaceTraces(nextTraces);
      _dragMoved = true;
    });
  }

  void _rotateTrace(_DragTarget target, GraphPoint point) {
    final traceIndex = target.traceIndex;
    final traceCenter = target.traceCenter;
    final sourceTraces = _dragOriginalTraces ?? _traces;
    if (traceIndex == null ||
        traceCenter == null ||
        traceIndex < 0 ||
        traceIndex >= sourceTraces.length) {
      return;
    }
    final currentAngle = math.atan2(
      point.y - traceCenter.y,
      point.x - traceCenter.x,
    );
    final deltaRadians = currentAngle - target.initialAngleRadians;
    final sourceTrace = sourceTraces[traceIndex];
    final nextTraces = <TraceGeometry>[..._traces];
    // Rotation is a canvas presentation edit. Geographic vertices remain the
    // source of truth for the property's map-derived measurements.
    nextTraces[traceIndex] = sourceTrace.transformCanvas(
      (p) => GraphPoint.fromOffset(
        _rotateOffset(p.offset, traceCenter.offset, deltaRadians),
      ),
    );

    setState(() {
      _document.replaceTraces(nextTraces);
      _dragMoved = true;
    });
  }

  void _moveSegment(_DragTarget target, GraphPoint point) {
    final index = target.segmentIndex;
    final originalPoint = target.originalPoint;
    final sourceSegments = _dragOriginalWallSegments ?? _wallSegments;
    if (index == null ||
        originalPoint == null ||
        index < 0 ||
        index >= sourceSegments.length) {
      return;
    }

    final delta = point.offset - originalPoint.offset;
    final nextSegments = <WallSegment>[..._wallSegments];
    nextSegments[index] = _translateSegment(sourceSegments[index], delta);
    setState(() {
      _wallSegments = nextSegments;
      _dragMoved = true;
    });
  }

  void _moveCalloutHandle(_DragTarget target, GraphPoint point) {
    final index = target.annotationIndex!;
    final original = _dragOriginalAnnotations![index];
    final properties = {...original.extraProperties};
    var center = original.point;
    if (target.kind == _DragKind.calloutTip) {
      properties.addAll({'calloutTipX': point.x, 'calloutTipY': point.y});
    } else {
      final box = target.originalBounds!;
      final opposite = [
        box.bottomRight,
        box.bottomLeft,
        box.topRight,
        box.topLeft,
      ][target.resizeHandleIndex];
      final width = (point.x - opposite.dx).abs().clamp(128.0, 720.0);
      final height = (point.y - opposite.dy).abs().clamp(48.0, 1200.0);
      center = GraphPoint(
        x: opposite.dx + (point.x < opposite.dx ? -width : width) / 2,
        y: opposite.dy + (point.y < opposite.dy ? -height : height) / 2,
      );
      properties.addAll({'calloutWidth': width, 'calloutHeight': height});
    }
    setState(() {
      _annotations = [..._annotations]..[index] = original.copyWith(
          point: center,
          extraProperties: properties,
        );
      _dragMoved = true;
    });
  }

  void _moveAnnotation(_DragTarget target, GraphPoint point) {
    final index = target.annotationIndex;
    if (index == null || index < 0 || index >= _annotations.length) {
      return;
    }

    final nextAnnotations = <GraphAnnotation>[..._annotations];
    final source = (_dragOriginalAnnotations ?? _annotations)[index];
    final original = target.originalPoint;
    final movedPoint =
        GraphAnnotationsPainter.isCallout(source) && original != null
            ? GraphPoint.fromOffset(
                source.point.offset + point.offset - original.offset,
              )
            : point;
    nextAnnotations[index] = nextAnnotations[index].copyWith(point: movedPoint);

    setState(() {
      _annotations = nextAnnotations;
      _dragMoved = true;
    });
  }

  void _moveWallEndpoint(_DragTarget target, GraphPoint point) {
    final originalPoint = target.originalPoint;
    if (originalPoint == null) {
      return;
    }

    final delta = Offset(point.x - originalPoint.x, point.y - originalPoint.y);
    final sourceSegments = _dragOriginalWallSegments ?? _wallSegments;
    final nextSegments = <WallSegment>[..._wallSegments];

    for (final ref in target.endpointRefs) {
      if (ref.segmentIndex < 0 ||
          ref.segmentIndex >= nextSegments.length ||
          ref.segmentIndex >= sourceSegments.length) {
        continue;
      }

      final segment = sourceSegments[ref.segmentIndex];
      final movedControlPoint = segment.controlPoint == null
          ? null
          : GraphPoint(
              x: segment.controlPoint!.x + (delta.dx * 0.5),
              y: segment.controlPoint!.y + (delta.dy * 0.5),
            );

      nextSegments[ref.segmentIndex] = ref.isStart
          ? segment.copyWith(start: point, controlPoint: movedControlPoint)
          : segment.copyWith(end: point, controlPoint: movedControlPoint);
    }

    setState(() {
      _wallSegments = nextSegments;
      if (target.movesActiveWallStart) {
        _activeWallStart = point;
      }
      if (target.movesActivePathStart) {
        _activePathStartPoint = point;
      }
      _dragMoved = true;
    });
  }

  void _moveShape(_DragTarget target, GraphPoint point) {
    final shapeIndex = target.shapeIndex;
    final originalPoint = target.originalPoint;
    if (shapeIndex == null ||
        originalPoint == null ||
        shapeIndex < 0 ||
        shapeIndex >= _shapes.length) {
      return;
    }

    final delta = Offset(point.x - originalPoint.x, point.y - originalPoint.y);
    final sourceSegments = _dragOriginalWallSegments ?? _wallSegments;
    final nextSegments = <WallSegment>[..._wallSegments];

    for (final segmentIndex in _uniqueShapeSegmentIndexes(
      _shapes[shapeIndex],
    )) {
      if (segmentIndex < 0 ||
          segmentIndex >= nextSegments.length ||
          segmentIndex >= sourceSegments.length) {
        continue;
      }

      nextSegments[segmentIndex] = _translateSegment(
        sourceSegments[segmentIndex],
        delta,
      );
    }

    setState(() {
      _wallSegments = nextSegments;
      _dragMoved = true;
    });
  }

  void _moveFreehand(_DragTarget target, GraphPoint point) {
    final index = target.freehandIndex;
    final originalPoint = target.originalPoint;
    if (index == null ||
        originalPoint == null ||
        index < 0 ||
        index >= _freehandStrokes.length) {
      return;
    }

    final sourceStrokes = _dragOriginalFreehandStrokes ?? _freehandStrokes;
    if (index >= sourceStrokes.length) {
      return;
    }

    final delta = Offset(point.x - originalPoint.x, point.y - originalPoint.y);
    final nextStrokes = <FreehandStroke>[..._freehandStrokes];
    final stroke = sourceStrokes[index];
    nextStrokes[index] = stroke.copyWith(
      points: [
        for (final strokePoint in stroke.points)
          GraphPoint.fromOffset(strokePoint.offset + delta),
      ],
    );

    setState(() {
      _freehandStrokes = nextStrokes;
      _dragMoved = true;
    });
  }

  void _resizeShape(_DragTarget target, GraphPoint point) {
    final shapeIndex = target.shapeIndex;
    final originalBounds = target.originalBounds;
    if (shapeIndex == null ||
        originalBounds == null ||
        shapeIndex < 0 ||
        shapeIndex >= _shapes.length) {
      return;
    }

    if (target.resizeHandleIndex >= 4) {
      final source = _dragOriginalWallSegments ?? _wallSegments;
      final indexes = _uniqueShapeSegmentIndexes(_shapes[shapeIndex]);
      final segments = indexes.map((i) => source[i]).toList();
      final updated = RectangleGeometry.moveEdge(
        segments,
        target.resizeHandleIndex - 4,
        point.offset - target.originalPoint!.offset,
      );
      setState(() {
        final next = [..._wallSegments];
        for (var i = 0; i < indexes.length; i++) {
          next[indexes[i]] = updated[i];
        }
        _wallSegments = next;
        _dragMoved = true;
      });
      return;
    }

    var nextBounds = _boundsForResizeHandle(
      originalBounds,
      target.resizeHandleIndex,
      point.offset,
    );
    final kind = _shapes[shapeIndex].extraProperties['basicShapeKind'];
    if (kind == 'circle' || kind == 'square') {
      final opposite = [
        originalBounds.bottomRight,
        originalBounds.bottomLeft,
        originalBounds.topLeft,
        originalBounds.topRight,
      ][target.resizeHandleIndex];
      nextBounds = _rectFromDrag(opposite, point.offset, forceSquare: true);
    }
    if (nextBounds.width < 24 || nextBounds.height < 24) {
      return;
    }

    final sourceSegments = _dragOriginalWallSegments ?? _wallSegments;
    final sourceShapes = _dragOriginalShapes ?? _shapes;
    final nextSegments = <WallSegment>[..._wallSegments];

    for (final segmentIndex in _uniqueShapeSegmentIndexes(
      sourceShapes[shapeIndex],
    )) {
      if (segmentIndex < 0 ||
          segmentIndex >= nextSegments.length ||
          segmentIndex >= sourceSegments.length) {
        continue;
      }

      nextSegments[segmentIndex] = _resizeSegment(
        sourceSegments[segmentIndex],
        originalBounds,
        nextBounds,
      );
    }

    setState(() {
      _wallSegments = nextSegments;
      _dragMoved = true;
    });
  }

  Rect _boundsForResizeHandle(
    Rect originalBounds,
    int handleIndex,
    Offset point,
  ) {
    return switch (handleIndex) {
      0 => Rect.fromPoints(point, originalBounds.bottomRight),
      1 => Rect.fromPoints(point, originalBounds.bottomLeft),
      2 => Rect.fromPoints(originalBounds.topLeft, point),
      3 => Rect.fromPoints(originalBounds.topRight, point),
      _ => originalBounds,
    };
  }

  WallSegment _resizeSegment(WallSegment segment, Rect from, Rect to) {
    return segment.copyWith(
      start: _resizePoint(segment.start, from, to),
      end: _resizePoint(segment.end, from, to),
      controlPoint: segment.controlPoint == null
          ? null
          : _resizePoint(segment.controlPoint!, from, to),
    );
  }

  GraphPoint _resizePoint(GraphPoint point, Rect from, Rect to) {
    final xRatio = from.width == 0 ? 0 : (point.x - from.left) / from.width;
    final yRatio = from.height == 0 ? 0 : (point.y - from.top) / from.height;
    return GraphPoint(
      x: to.left + (to.width * xRatio),
      y: to.top + (to.height * yRatio),
    );
  }

  void _rotateShape(_DragTarget target, GraphPoint point) {
    final shapeIndex = target.shapeIndex;
    final shapeCenter = target.shapeCenter;
    if (shapeIndex == null ||
        shapeCenter == null ||
        shapeIndex < 0 ||
        shapeIndex >= _shapes.length) {
      return;
    }

    final currentAngle = math.atan2(
      point.y - shapeCenter.y,
      point.x - shapeCenter.x,
    );
    final deltaRadians = currentAngle - target.initialAngleRadians;
    final center = shapeCenter.offset;
    final sourceSegments = _dragOriginalWallSegments ?? _wallSegments;
    final sourceShapes = _dragOriginalShapes ?? _shapes;
    final nextSegments = <WallSegment>[..._wallSegments];
    final nextShapes = <GraphShape>[..._shapes];

    for (final segmentIndex in _uniqueShapeSegmentIndexes(
      sourceShapes[shapeIndex],
    )) {
      if (segmentIndex < 0 ||
          segmentIndex >= nextSegments.length ||
          segmentIndex >= sourceSegments.length) {
        continue;
      }

      nextSegments[segmentIndex] = _rotateSegment(
        sourceSegments[segmentIndex],
        center,
        deltaRadians,
      );
    }

    nextShapes[shapeIndex] = sourceShapes[shapeIndex].copyWith(
      rotationDegrees: _normalizeDegrees(
        target.originalRotationDegrees + _radiansToDegrees(deltaRadians),
      ),
    );

    setState(() {
      _wallSegments = nextSegments;
      _shapes = nextShapes;
      _dragMoved = true;
    });
  }

  List<int> _uniqueShapeSegmentIndexes(GraphShape shape) {
    return shape.segmentIndexes.toSet().toList();
  }

  WallSegment _translateSegment(WallSegment segment, Offset delta) {
    return segment.copyWith(
      start: GraphPoint.fromOffset(segment.start.offset + delta),
      end: GraphPoint.fromOffset(segment.end.offset + delta),
      controlPoint: segment.controlPoint == null
          ? null
          : GraphPoint.fromOffset(segment.controlPoint!.offset + delta),
    );
  }

  WallSegment _rotateSegment(
    WallSegment segment,
    Offset center,
    double radians,
  ) {
    return segment.copyWith(
      start: GraphPoint.fromOffset(
        _rotateOffset(segment.start.offset, center, radians),
      ),
      end: GraphPoint.fromOffset(
        _rotateOffset(segment.end.offset, center, radians),
      ),
      controlPoint: segment.controlPoint == null
          ? null
          : GraphPoint.fromOffset(
              _rotateOffset(segment.controlPoint!.offset, center, radians),
            ),
    );
  }

  Offset _rotateOffset(Offset point, Offset center, double radians) {
    final translated = point - center;
    final cosTheta = math.cos(radians);
    final sinTheta = math.sin(radians);

    return Offset(
          (translated.dx * cosTheta) - (translated.dy * sinTheta),
          (translated.dx * sinTheta) + (translated.dy * cosTheta),
        ) +
        center;
  }

  double _radiansToDegrees(double radians) => radians * 180 / math.pi;

  double _normalizeDegrees(double degrees) {
    final normalized = degrees % 360;
    return normalized < 0 ? normalized + 360 : normalized;
  }

  void _finishActiveDrag() {
    if (!_dragMoved) {
      return;
    }

    final originalWallSegments = _dragOriginalWallSegments;
    final originalAnnotations = _dragOriginalAnnotations;
    final originalShapes = _dragOriginalShapes;
    final originalFreehandStrokes = _dragOriginalFreehandStrokes;
    final originalTraces = _dragOriginalTraces;

    if (originalWallSegments == null ||
        originalAnnotations == null ||
        originalShapes == null ||
        originalFreehandStrokes == null ||
        originalTraces == null) {
      return;
    }

    setState(() {
      _undoStack.add(
        _UndoEntry(
          _UndoKind.move,
          previousWallSegments: originalWallSegments,
          previousAnnotations: originalAnnotations,
          previousShapes: originalShapes,
          previousFreehandStrokes: originalFreehandStrokes,
          previousTraces: originalTraces,
          previousActiveWallStart: _dragOriginalActiveWallStart,
          previousActivePathStartPoint: _dragOriginalActivePathStartPoint,
          previousActivePathStartSegmentIndex:
              _dragOriginalActivePathStartSegmentIndex,
        ),
      );
      _canvasStatus = 'Move saved';
    });
  }

  Future<void> _addPlaceholderAnnotation(Offset canvasOffset) async {
    final tappedPoint = GraphPoint.fromOffset(canvasOffset);
    var annotation = _buildAnnotationForSelectedTool(tappedPoint);
    final layer = _layerForAnnotation(annotation);

    if (_isLayerLocked(layer)) {
      _showCanvasMessage(
        layer == _GraphLayer.photos
            ? 'Photos layer is locked'
            : '${_layerLabel(layer)} layer is locked',
      );
      return;
    }

    if (annotation.kind == GraphAnnotationKind.photo) {
      await _addPhotoMarker(tappedPoint);
      return;
    }

    if (annotation.kind == GraphAnnotationKind.marker &&
        annotation.markerType == GraphMarkerType.moisture) {
      final moisture = await showDialog<String>(
        context: context,
        builder: (_) => const MoistureReadingDialog(),
      );
      if (!mounted || moisture == null) {
        return;
      }
      final value = double.tryParse(moisture.replaceAll('%', '').trim());
      if (value == null || value < 0) {
        _showCanvasMessage('Enter a valid moisture percentage');
        return;
      }
      final condition = value > 20
          ? 'Immediate Attention Needed'
          : value >= 10 && value <= 15
              ? 'Good'
              : 'High Moisture';
      final formatted = '${value.round()}% — $condition';
      annotation = annotation.copyWith(
        label: formatted,
        note: formatted,
        color: moistureMarkerColor(value),
        extraProperties: {
          ...annotation.extraProperties,
          'moisturePercentage': value,
        },
      );
    } else if (annotation.kind == GraphAnnotationKind.marker &&
        annotation.markerType == GraphMarkerType.treatmentNote) {
      final note = await _showTextLabelDialog(
        title: 'Treatment note',
        initialText: 'Treatment Note',
      );
      if (!mounted || note == null) {
        return;
      }
      annotation = annotation.copyWith(label: note, note: note);
    }

    setState(() {
      _annotations = <GraphAnnotation>[..._annotations, annotation];
      _undoStack.add(const _UndoEntry(_UndoKind.annotation));
      _canvasStatus = '${annotation.label} placed';
    });
  }

  void _handleTextTap(Offset canvasOffset) {
    if (_isLayerLocked(_GraphLayer.inspections)) {
      _showCanvasMessage('Inspections layer is locked');
      return;
    }

    final existingTextIndex = _findTextAnnotationIndex(canvasOffset);

    if (existingTextIndex != null) {
      _editTextAnnotation(existingTextIndex);
      return;
    }

    _addTextAnnotation(canvasOffset);
  }

  void _addTextAnnotation(Offset canvasOffset) {
    final annotation = GraphAnnotation(
      kind: GraphAnnotationKind.text,
      point: GraphPoint.fromOffset(canvasOffset),
      label: '',
      fontSize: _defaultTextFontSize,
      bold: _defaultTextBold,
      textColor: _defaultTextColor,
      backgroundColor: _defaultTextBackground,
      borderColor: _defaultTextBorder,
    );

    setState(() {
      _annotations = <GraphAnnotation>[..._annotations, annotation];
      _selection = _Selection.annotation(_annotations.length - 1);
      _interaction.setSelected(_interactionReference(_selection!));
      _canvasStatus = 'Type the note on the graph';
    });
    _beginInlineTextEditing(_annotations.length - 1, isNew: true);
  }

  void _editTextAnnotation(int index) {
    if (index < 0 || index >= _annotations.length) {
      return;
    }
    _beginInlineTextEditing(index);
  }

  void _beginInlineTextEditing(int index, {bool isNew = false}) {
    if (index < 0 || index >= _annotations.length) return;
    final annotation = _annotations[index];
    _inlineTextController.value = TextEditingValue(
      text: isNew ? '' : annotation.label,
      selection: TextSelection.collapsed(
        offset: isNew ? 0 : annotation.label.length,
      ),
    );

    setState(() {
      _inlineTextAnnotationIndex = index;
      _inlineTextPreviousAnnotation = annotation;
      _inlineTextIsNew = isNew;
      _interaction.setTextEditing(true);
      _canvasStatus = 'Type directly on the graph, then press Enter';
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _isInlineTextEditing) {
        _inlineTextFocusNode.requestFocus();
      }
    });
  }

  void _finishInlineTextEditing() {
    final shapeIndex = _inlineTextShapeIndex;
    if (shapeIndex != null) {
      final before = _inlineShapeSnapshot;
      setState(() {
        final next = [..._shapes];
        next[shapeIndex] = next[shapeIndex].copyWith(
          text: _inlineTextController.text.trim(),
        );
        _shapes = next;
        if (before != null) {
          _undoStack.add(
            _UndoEntry(_UndoKind.snapshot, previousSnapshot: before),
          );
        }
        _clearInlineTextEditing();
      });
      return;
    }
    final index = _inlineTextAnnotationIndex;
    final previous = _inlineTextPreviousAnnotation;
    if (index == null || previous == null || index >= _annotations.length) {
      return;
    }

    final text = _inlineTextController.text.trim();
    final isNew = _inlineTextIsNew;
    final nextAnnotations = <GraphAnnotation>[..._annotations];
    if (text.isEmpty && isNew) {
      nextAnnotations.removeAt(index);
      setState(() {
        _annotations = nextAnnotations;
        _selection = null;
        _interaction.setSelected(null);
        _clearInlineTextEditing();
        _canvasStatus = 'Empty note discarded';
      });
      return;
    }

    if (text.isNotEmpty && text != previous.label) {
      nextAnnotations[index] = previous.copyWith(
        label: text,
        note: previous.markerType == GraphMarkerType.treatmentNote
            ? text
            : previous.note,
      );
      setState(() {
        _annotations = nextAnnotations;
        _undoStack.add(
          isNew
              ? const _UndoEntry(_UndoKind.annotation)
              : _UndoEntry(
                  _UndoKind.textEdit,
                  annotationIndex: index,
                  previousAnnotation: previous,
                ),
        );
        _clearInlineTextEditing();
        _canvasStatus = isNew ? 'Note placed' : 'Note updated';
      });
      return;
    }

    setState(_clearInlineTextEditing);
  }

  void _clearInlineTextEditing() {
    _inlineTextShapeIndex = null;
    _inlineShapeSnapshot = null;
    _inlineTextAnnotationIndex = null;
    _inlineTextPreviousAnnotation = null;
    _inlineTextIsNew = false;
    _interaction.setTextEditing(false);
  }

  void _editShapeText(int index) {
    if (index < 0 || index >= _shapes.length || _shapes[index].isStructure) {
      return;
    }
    if (_isLayerLocked(_GraphLayer.shapes)) {
      _showCanvasMessage('Shapes layer is locked');
      return;
    }

    final shape = _shapes[index];
    setState(() {
      _inlineShapeSnapshot = _EditorSnapshot.capture(this);
      _inlineTextShapeIndex = index;
      _inlineTextController.text = shape.text;
      _interaction.setTextEditing(true);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _inlineTextFocusNode.requestFocus();
    });
  }

  Future<String?> _showTextLabelDialog({
    bool numeric = false,
    required String title,
    required String initialText,
  }) async {
    final text = await showDialog<String>(
      context: context,
      builder: (context) => _TextLabelDialog(
        numeric: numeric,
        title: title,
        initialText: initialText,
      ),
    );

    if (text == null || text.isEmpty) {
      return null;
    }

    return text;
  }

  int? _findTextAnnotationIndex(Offset canvasOffset) {
    for (var i = _annotations.length - 1; i >= 0; i -= 1) {
      final annotation = _annotations[i];

      if (annotation.kind != GraphAnnotationKind.text) {
        continue;
      }

      if (!_isAnnotationVisible(annotation)) {
        continue;
      }

      if (CalloutGeometry.tip(annotation) != null &&
          CalloutGeometry.box(annotation).contains(canvasOffset)) {
        return i;
      }
      final halfWidth =
          ((annotation.label.length * 8) + 24).clamp(56, 170).toDouble() / 2;
      const halfHeight = 24.0;
      final dx = (canvasOffset.dx - annotation.point.x).abs();
      final dy = (canvasOffset.dy - annotation.point.y).abs();

      if (dx <= halfWidth && dy <= halfHeight) {
        return i;
      }
    }

    return null;
  }

  GraphAnnotation _buildAnnotationForSelectedTool(GraphPoint point) {
    switch (_selectedTool) {
      case CanvasTool.select:
      case CanvasTool.pan:
      case CanvasTool.structure:
      case CanvasTool.rectangle:
      case CanvasTool.square:
      case CanvasTool.circle:
      case CanvasTool.ellipse:
      case CanvasTool.triangle:
      case CanvasTool.curve:
      case CanvasTool.wall:
      case CanvasTool.arrow:
      case CanvasTool.freehand:
      case CanvasTool.callout:
        throw StateError('Drawing tools are not annotations.');
      case CanvasTool.marker:
        return GraphAnnotation(
          kind: GraphAnnotationKind.marker,
          point: point,
          label: _selectedMarkerType.shortLabel,
          markerType: _selectedMarkerType,
          color: _selectedMarkerColor,
          size: _selectedMarkerSize,
        );
      case CanvasTool.photo:
        return GraphAnnotation(
          kind: GraphAnnotationKind.photo,
          point: point,
          label: 'Photo ${_photoCount + 1}',
          markerType: GraphMarkerType.camera,
          color: GraphMarkerType.camera.defaultColor,
        );
      case CanvasTool.text:
        throw StateError(
          'Text annotations are created through the text dialog.',
        );
    }
  }

  int get _photoCount {
    return _annotations
        .where((annotation) => annotation.kind == GraphAnnotationKind.photo)
        .length;
  }

  void _finishWallPath({
    bool closeShapeDefault = false,
    bool autoFinish = false,
  }) {
    if (_selectedTool == CanvasTool.structure) {
      _finishStructurePath();
      return;
    }
    _finishWallPathAsync(
      closeShapeDefault: closeShapeDefault,
      autoFinish: autoFinish,
    );
  }

  Future<void> _finishWallPathAsync({
    bool closeShapeDefault = false,
    bool autoFinish = false,
  }) async {
    if (_activeWallStart == null) {
      _showCanvasMessage('No active wall shape to finish');
      return;
    }

    if (_isLayerLocked(_GraphLayer.shapes)) {
      _showCanvasMessage('Shapes layer is locked');
      return;
    }

    final startSegmentIndex =
        _activePathStartSegmentIndex ?? _wallSegments.length;
    final pathSegmentCount = _wallSegments.length - startSegmentIndex;

    if (pathSegmentCount <= 0) {
      setState(() {
        _activeWallStart = null;
        _activePathStartPoint = null;
        _pendingCurveControlPoint = null;
        _previewSegment = null;
        _activePathStartSegmentIndex = null;
        if (_undoStack.isNotEmpty &&
            _undoStack.last.kind == _UndoKind.wallStart) {
          _undoStack.removeLast();
        }
        _canvasStatus = 'Start point cleared';
      });
      return;
    }

    final pathStartPoint = _activePathStartPoint;
    final activeWallStart = _activeWallStart;
    final pathReturnsToStart = pathStartPoint != null &&
        activeWallStart != null &&
        pathSegmentCount >= 2 &&
        activeWallStart.distanceTo(pathStartPoint) <= _minimumWallLength;
    final canAddClosingSegment = pathStartPoint != null &&
        activeWallStart != null &&
        pathSegmentCount >= 2 &&
        activeWallStart.distanceTo(pathStartPoint) > _minimumWallLength;
    final canCloseShape = _selectedTool != CanvasTool.wall &&
        (pathReturnsToStart || canAddClosingSegment);
    final defaultName = _selectedDrawingPreset?.label ??
        '${_selectedTool == CanvasTool.wall ? 'Line' : 'Shape'} ${_shapes.length + 1}';
    final result =
        (autoFinish || _sketchFirst || _selectedTool == CanvasTool.wall)
            ? _FinishShapeResult(
                name: defaultName,
                closeShape: _sketchFirst || _selectedTool == CanvasTool.wall
                    ? false
                    : canCloseShape,
                fillColor: _currentShapeFillColor,
                fillOpacity: _currentShapeFillOpacity,
                borderColor: _currentShapeBorderColor,
                borderWidth: _currentShapeBorderWidth,
                pattern: _currentShapePattern,
              )
            : await _showFinishShapeDialog(
                canCloseShape: canCloseShape,
                closeShapeDefault:
                    (closeShapeDefault || pathReturnsToStart) && canCloseShape,
                defaultName: defaultName,
              );

    if (!mounted || result == null) {
      return;
    }

    setState(() {
      final previousActiveWallStart = _activeWallStart;
      final previousActivePathStartPoint = _activePathStartPoint;
      final previousActivePathStartSegmentIndex = _activePathStartSegmentIndex;
      var addedSegmentCount = 0;
      final shapeSegmentIndexes = <int>[
        for (var i = startSegmentIndex; i < _wallSegments.length; i += 1) i,
      ];

      if (result.closeShape && canAddClosingSegment) {
        final closingSegment = WallSegment(
          start: _activeWallStart!,
          end: _activePathStartPoint!,
          color: _currentLineColor,
          strokeWidth: _currentLineWidth,
          pattern: _currentLinePattern,
        );
        shapeSegmentIndexes.add(_wallSegments.length);
        _wallSegments = <WallSegment>[..._wallSegments, closingSegment];
        addedSegmentCount = 1;
      }

      final shape = GraphShape(
        name: result.name,
        segmentIndexes: shapeSegmentIndexes,
        fillColor: result.fillColor,
        fillOpacity: result.fillOpacity,
        borderColor: result.borderColor,
        borderWidth: result.borderWidth,
        pattern: result.pattern,
        closed: result.closeShape && canCloseShape,
        rotationDegrees: 0,
        preset: _selectedDrawingPreset,
        extraProperties: {'sourceTool': _selectedTool.name},
      );

      _shapes = <GraphShape>[..._shapes, shape];
      _selection = _Selection.shape(_shapes.length - 1);
      _interaction.setSelected(_interactionReference(_selection!));
      _activeWallStart = null;
      _activePathStartPoint = null;
      _pendingCurveControlPoint = null;
      _previewSegment = null;
      _activePathStartSegmentIndex = null;
      _undoStack.add(
        _UndoEntry(
          _UndoKind.shapeFinish,
          shapeIndex: _shapes.length - 1,
          addedSegmentCount: addedSegmentCount,
          previousActiveWallStart: previousActiveWallStart,
          previousActivePathStartPoint: previousActivePathStartPoint,
          previousActivePathStartSegmentIndex:
              previousActivePathStartSegmentIndex,
        ),
      );
      _canvasStatus = 'Shape finished: ${shape.name}';
      _interaction.selectTool(CanvasTool.select);
    });
    _classifySketch(_shapes.length - 1);
  }

  Future<_FinishShapeResult?> _showFinishShapeDialog({
    required bool canCloseShape,
    required bool closeShapeDefault,
    required String defaultName,
  }) async {
    final nameController = TextEditingController(text: defaultName);
    var closeShape = closeShapeDefault || canCloseShape;
    var fillChoice = _shapeFillChoiceForColor(_currentShapeFillColor);
    var borderChoice = _shapeBorderChoiceForColor(_currentShapeBorderColor);
    var borderWidth = _currentShapeBorderWidth;
    var pattern = _currentShapePattern;

    final result = await showDialog<_FinishShapeResult>(
      context: context,
      builder: (context) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            return AlertDialog(
              title: const Text('Close shape?'),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TextField(
                      controller: nameController,
                      autofocus: true,
                      decoration: const InputDecoration(
                        labelText: 'Shape name',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 12),
                    CheckboxListTile(
                      value: closeShape,
                      enabled: canCloseShape,
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Close shape'),
                      controlAffinity: ListTileControlAffinity.leading,
                      onChanged: (value) {
                        if (value == null) {
                          return;
                        }

                        setDialogState(() {
                          closeShape = value;
                        });
                      },
                    ),
                    const SizedBox(height: 8),
                    DropdownButtonFormField<_ShapeFillChoice>(
                      initialValue: fillChoice,
                      decoration: const InputDecoration(
                        labelText: 'Transparent fill',
                        border: OutlineInputBorder(),
                      ),
                      items: _ShapeFillChoice.values
                          .map(
                            (choice) => DropdownMenuItem(
                              value: choice,
                              child: _ColorChoiceLabel(
                                label: choice.label,
                                color: choice.color,
                              ),
                            ),
                          )
                          .toList(),
                      onChanged: (value) {
                        if (value == null) {
                          return;
                        }

                        setDialogState(() {
                          fillChoice = value;
                        });
                      },
                    ),
                    const SizedBox(height: 12),
                    DropdownButtonFormField<_ShapeBorderChoice>(
                      initialValue: borderChoice,
                      decoration: const InputDecoration(
                        labelText: 'Border color',
                        border: OutlineInputBorder(),
                      ),
                      items: _ShapeBorderChoice.values
                          .map(
                            (choice) => DropdownMenuItem(
                              value: choice,
                              child: _ColorChoiceLabel(
                                label: choice.label,
                                color: choice.color,
                              ),
                            ),
                          )
                          .toList(),
                      onChanged: (value) {
                        if (value == null) {
                          return;
                        }

                        setDialogState(() {
                          borderChoice = value;
                        });
                      },
                    ),
                    const SizedBox(height: 12),
                    DropdownButtonFormField<double>(
                      initialValue: borderWidth,
                      decoration: const InputDecoration(
                        labelText: 'Border width',
                        border: OutlineInputBorder(),
                      ),
                      items: const [
                        DropdownMenuItem(value: 2.0, child: Text('Thin')),
                        DropdownMenuItem(value: 3.0, child: Text('Medium')),
                        DropdownMenuItem(value: 5.0, child: Text('Heavy')),
                      ],
                      onChanged: (value) {
                        if (value == null) {
                          return;
                        }

                        setDialogState(() {
                          borderWidth = value;
                        });
                      },
                    ),
                    const SizedBox(height: 12),
                    DropdownButtonFormField<GraphShapePattern>(
                      initialValue: pattern,
                      decoration: const InputDecoration(
                        labelText: 'Pattern',
                        border: OutlineInputBorder(),
                      ),
                      items: GraphShapePattern.values
                          .map(
                            (pattern) => DropdownMenuItem(
                              value: pattern,
                              child: Text(_patternLabel(pattern)),
                            ),
                          )
                          .toList(),
                      onChanged: (value) {
                        if (value == null) {
                          return;
                        }

                        setDialogState(() {
                          pattern = value;
                        });
                      },
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('Cancel'),
                ),
                FilledButton(
                  onPressed: () {
                    final name = nameController.text.trim().isEmpty
                        ? defaultName
                        : nameController.text.trim();
                    Navigator.of(context).pop(
                      _FinishShapeResult(
                        name: name,
                        closeShape: closeShape,
                        fillColor: fillChoice.color,
                        fillOpacity: fillChoice.opacity,
                        borderColor: borderChoice.color,
                        borderWidth: borderWidth,
                        pattern: pattern,
                      ),
                    );
                  },
                  child: const Text('Close Shape'),
                ),
              ],
            );
          },
        );
      },
    );

    // The route is popped before its reverse animation releases the text
    // field. Disposing immediately can leave that field listening to a dead
    // controller for one frame.
    await Future<void>.delayed(kThemeAnimationDuration);
    nameController.dispose();

    return result;
  }

  void _undoLastAction() {
    if (_removeLatestDraftPoint()) {
      return;
    }

    if (_undoStack.isEmpty) {
      _showCanvasMessage('Nothing to undo');
      return;
    }

    final undoEntry = _undoStack.removeLast();
    final redoEntry = _RedoEntry(
      snapshot: _EditorSnapshot.capture(this),
      undoEntry: undoEntry,
    );

    _applyingHistory = true;
    setState(() {
      switch (undoEntry.kind) {
        case _UndoKind.snapshot:
          undoEntry.previousSnapshot?.restore(this);
          _selection = null;
          _interaction.setSelected(null);
          _canvasStatus = 'Action undone';
          break;
        case _UndoKind.wallStart:
          _activeWallStart = null;
          _activePathStartPoint = null;
          _pendingCurveControlPoint = null;
          _previewSegment = null;
          _activePathStartSegmentIndex = null;
          _canvasStatus = 'Wall start removed';
          break;
        case _UndoKind.wallSegment:
          _undoWallSegment();
          break;
        case _UndoKind.annotation:
          _undoAnnotation();
          break;
        case _UndoKind.freehand:
          _undoFreehand();
          break;
        case _UndoKind.textEdit:
          _undoTextEdit(undoEntry);
          break;
        case _UndoKind.move:
          _undoMove(undoEntry);
          break;
        case _UndoKind.shapeFinish:
          _undoShapeFinish(undoEntry);
          break;
      }
    });
    _applyingHistory = false;
    _redoStack.add(redoEntry);
  }

  void _redoLastAction() {
    if (_redoStack.isEmpty) {
      _showCanvasMessage('Nothing to redo');
      return;
    }

    final redoEntry = _redoStack.removeLast();
    _applyingHistory = true;
    setState(() {
      redoEntry.snapshot.restore(this);
      _undoStack.add(redoEntry.undoEntry);
      _canvasStatus = 'Action restored';
    });
    _applyingHistory = false;
  }

  void _undoWallSegment() {
    if (_wallSegments.isEmpty) {
      _canvasStatus = 'No wall segment to undo';
      return;
    }

    final removedSegment = _wallSegments.last;

    _wallSegments = _wallSegments.sublist(0, _wallSegments.length - 1);
    _activeWallStart = removedSegment.start;
    _pendingCurveControlPoint = null;
    _previewSegment = null;
    if (_activePathStartSegmentIndex != null &&
        _wallSegments.length <= _activePathStartSegmentIndex!) {
      _activePathStartPoint = removedSegment.start;
    }
    _canvasStatus = 'Last wall removed';
  }

  void _undoAnnotation() {
    if (_annotations.isEmpty) {
      _canvasStatus = 'No item to undo';
      return;
    }

    _annotations = _annotations.sublist(0, _annotations.length - 1);
    _canvasStatus = 'Last item removed';
  }

  void _undoFreehand() {
    if (_freehandStrokes.isEmpty) {
      _canvasStatus = 'No freehand stroke to undo';
      return;
    }

    _freehandStrokes = _freehandStrokes.sublist(0, _freehandStrokes.length - 1);
    _canvasStatus = 'Last freehand stroke removed';
  }

  void _undoTextEdit(_UndoEntry undoEntry) {
    final index = undoEntry.annotationIndex;
    final previousAnnotation = undoEntry.previousAnnotation;

    if (index == null ||
        previousAnnotation == null ||
        index < 0 ||
        index >= _annotations.length) {
      _canvasStatus = 'Text edit could not be undone';
      return;
    }

    final nextAnnotations = <GraphAnnotation>[..._annotations];
    nextAnnotations[index] = previousAnnotation;
    _annotations = nextAnnotations;
    _canvasStatus = 'Text edit undone';
  }

  void _undoMove(_UndoEntry undoEntry) {
    final previousWallSegments = undoEntry.previousWallSegments;
    final previousAnnotations = undoEntry.previousAnnotations;
    final previousShapes = undoEntry.previousShapes;
    final previousFreehandStrokes = undoEntry.previousFreehandStrokes;
    final previousTraces = undoEntry.previousTraces;

    if (previousWallSegments == null ||
        previousAnnotations == null ||
        previousShapes == null ||
        previousFreehandStrokes == null ||
        previousTraces == null) {
      _canvasStatus = 'Move could not be undone';
      return;
    }

    _wallSegments = previousWallSegments;
    _annotations = previousAnnotations;
    _shapes = previousShapes;
    _freehandStrokes = previousFreehandStrokes;
    _document.replaceTraces(previousTraces);
    _activeWallStart = undoEntry.previousActiveWallStart;
    _activePathStartPoint = undoEntry.previousActivePathStartPoint;
    _pendingCurveControlPoint = null;
    _previewSegment = null;
    _activePathStartSegmentIndex =
        undoEntry.previousActivePathStartSegmentIndex;
    _canvasStatus = 'Move undone';
  }

  void _undoShapeFinish(_UndoEntry undoEntry) {
    final shapeIndex = undoEntry.shapeIndex;

    if (shapeIndex != null && shapeIndex >= 0 && shapeIndex < _shapes.length) {
      final nextShapes = <GraphShape>[..._shapes]..removeAt(shapeIndex);
      _shapes = nextShapes;
    } else if (_shapes.isNotEmpty) {
      _shapes = _shapes.sublist(0, _shapes.length - 1);
    }

    if (undoEntry.addedSegmentCount > 0 &&
        undoEntry.addedSegmentCount <= _wallSegments.length) {
      _wallSegments = _wallSegments.sublist(
        0,
        _wallSegments.length - undoEntry.addedSegmentCount,
      );
    }

    _activeWallStart = undoEntry.previousActiveWallStart;
    _activePathStartPoint = undoEntry.previousActivePathStartPoint;
    _pendingCurveControlPoint = null;
    _previewSegment = null;
    _activePathStartSegmentIndex =
        undoEntry.previousActivePathStartSegmentIndex;
    _canvasStatus = 'Shape finish undone';
  }

  void _deleteSelection() {
    final currentSelection = _selection;

    if (currentSelection == null) {
      _showCanvasMessage('Nothing selected');
      return;
    }

    if (!_isSelectionEditable(currentSelection)) {
      _showCanvasMessage('Selected layer is locked');
      return;
    }

    _recordSnapshotUndo();
    setState(() {
      _clearObjectInteraction();
      switch (currentSelection.kind) {
        case _SelectionKind.annotation:
          final index = currentSelection.index;
          if (index >= 0 && index < _annotations.length) {
            _annotations = <GraphAnnotation>[..._annotations]..removeAt(index);
            _canvasStatus = 'Item deleted';
          }
          break;
        case _SelectionKind.segment:
          final index = currentSelection.index;
          if (index >= 0 && index < _wallSegments.length) {
            _removeSegmentAt(index);
            _canvasStatus = 'Line deleted';
          }
          break;
        case _SelectionKind.shape:
          final index = currentSelection.index;
          if (index >= 0 && index < _shapes.length) {
            _removeShapeAt(index);
            _canvasStatus = 'Shape deleted';
          }
          break;
        case _SelectionKind.freehand:
          final index = currentSelection.index;
          if (index >= 0 && index < _freehandStrokes.length) {
            _freehandStrokes = <FreehandStroke>[..._freehandStrokes]
              ..removeAt(index);
            _canvasStatus = 'Freehand stroke deleted';
          }
          break;
        case _SelectionKind.trace:
          final index = currentSelection.index;
          if (index >= 0 && index < _traces.length) {
            final nextTraces = <TraceGeometry>[..._traces]..removeAt(index);
            _document.replaceTraces(nextTraces);
            _canvasStatus = 'Trace deleted';
          }
          break;
      }

      _selection = null;
      _interaction.setSelected(null);
    });
  }

  void _duplicateSelection() {
    final currentSelection = _selection;

    if (currentSelection == null) {
      _showCanvasMessage('Nothing selected');
      return;
    }

    if (!_isSelectionEditable(currentSelection)) {
      _showCanvasMessage('Selected layer is locked');
      return;
    }

    const duplicateOffset = Offset(36, 36);

    _recordSnapshotUndo();
    setState(() {
      switch (currentSelection.kind) {
        case _SelectionKind.annotation:
          final index = currentSelection.index;
          if (index >= 0 && index < _annotations.length) {
            final annotation = _annotations[index];
            final duplicated = annotation.copyWith(
              point: GraphPoint.fromOffset(
                annotation.point.offset + duplicateOffset,
              ),
              label: '${annotation.label} Copy',
            );
            _annotations = <GraphAnnotation>[..._annotations, duplicated];
            _selection = _Selection.annotation(_annotations.length - 1);
            _canvasStatus = 'Item duplicated';
          }
          break;
        case _SelectionKind.segment:
          final index = currentSelection.index;
          if (index >= 0 && index < _wallSegments.length) {
            final segment = _wallSegments[index];
            final duplicated = segment.copyWith(
              start: GraphPoint.fromOffset(
                segment.start.offset + duplicateOffset,
              ),
              end: GraphPoint.fromOffset(segment.end.offset + duplicateOffset),
              controlPoint: segment.controlPoint == null
                  ? null
                  : GraphPoint.fromOffset(
                      segment.controlPoint!.offset + duplicateOffset,
                    ),
            );
            _wallSegments = <WallSegment>[..._wallSegments, duplicated];
            _selection = _Selection.segment(_wallSegments.length - 1);
            _canvasStatus = 'Line duplicated';
          }
          break;
        case _SelectionKind.shape:
          final index = currentSelection.index;
          if (index >= 0 && index < _shapes.length) {
            _duplicateShape(index, duplicateOffset);
          }
          break;
        case _SelectionKind.freehand:
          final index = currentSelection.index;
          if (index >= 0 && index < _freehandStrokes.length) {
            final stroke = _freehandStrokes[index];
            final duplicated = stroke.copyWith(
              points: [
                for (final point in stroke.points)
                  GraphPoint.fromOffset(point.offset + duplicateOffset),
              ],
            );
            _freehandStrokes = <FreehandStroke>[
              ..._freehandStrokes,
              duplicated,
            ];
            _selection = _Selection.freehand(_freehandStrokes.length - 1);
            _canvasStatus = 'Freehand stroke duplicated';
          }
          break;
        case _SelectionKind.trace:
          _canvasStatus = 'Trace duplication is not available';
          break;
      }
    });
  }

  void _copySelection() {
    final currentSelection = _selection;
    if (currentSelection == null) {
      _showCanvasMessage('Nothing selected');
      return;
    }

    setState(() {
      _clipboardItem = _ClipboardItem(currentSelection);
      _canvasStatus = 'Copied';
    });
  }

  void _pasteClipboard() {
    final clipboardItem = _clipboardItem;
    if (clipboardItem == null) {
      _showCanvasMessage('Clipboard is empty');
      return;
    }

    _selection = clipboardItem.selection;
    _duplicateSelection();
  }

  void _reorderSelection(_ReorderDirection direction) {
    final currentSelection = _selection;
    if (currentSelection == null) {
      _showCanvasMessage('Nothing selected');
      return;
    }

    _recordSnapshotUndo();
    setState(() {
      switch (currentSelection.kind) {
        case _SelectionKind.annotation:
          _annotations = _reorderedList(
            _annotations,
            currentSelection.index,
            direction,
          );
          _selection = _Selection.annotation(
            _nextReorderIndex(
              _annotations.length,
              currentSelection.index,
              direction,
            ),
          );
          break;
        case _SelectionKind.shape:
          _shapes = _reorderedList(_shapes, currentSelection.index, direction);
          _selection = _Selection.shape(
            _nextReorderIndex(
              _shapes.length,
              currentSelection.index,
              direction,
            ),
          );
          break;
        case _SelectionKind.segment:
        case _SelectionKind.freehand:
        case _SelectionKind.trace:
          _canvasStatus = 'Layer order applies to markers and shapes';
          return;
      }
      _canvasStatus = 'Layer order updated';
    });
  }

  List<T> _reorderedList<T>(
    List<T> items,
    int index,
    _ReorderDirection direction,
  ) {
    if (index < 0 || index >= items.length || items.length < 2) {
      return items;
    }

    final nextItems = <T>[...items];
    final item = nextItems.removeAt(index);
    final nextIndex = _nextReorderIndex(items.length, index, direction);
    nextItems.insert(nextIndex, item);
    return nextItems;
  }

  int _nextReorderIndex(int length, int index, _ReorderDirection direction) {
    return switch (direction) {
      _ReorderDirection.forward => math.min(index + 1, length - 1),
      _ReorderDirection.backward => math.max(index - 1, 0),
      _ReorderDirection.front => length - 1,
      _ReorderDirection.back => 0,
    };
  }

  void _setSelectedLayerLocked(bool locked) {
    final currentSelection = _selection;
    if (currentSelection == null) {
      _showCanvasMessage('Nothing selected');
      return;
    }

    final layer = _layerForSelection(currentSelection);
    setState(() {
      final current = _layerSettings[layer] ?? const _LayerSettings();
      _setLayerSettings(layer, current.copyWith(locked: locked));
      _canvasStatus =
          '${_layerLabel(layer)} layer ${locked ? 'locked' : 'unlocked'}';
    });
  }

  void _removeSegmentAt(int removedIndex) {
    _wallSegments = <WallSegment>[..._wallSegments]..removeAt(removedIndex);
    final nextShapes = <GraphShape>[];

    for (final shape in _shapes) {
      final nextIndexes = <int>[];

      for (final segmentIndex in shape.segmentIndexes) {
        if (segmentIndex == removedIndex) {
          continue;
        }

        nextIndexes.add(
          segmentIndex > removedIndex ? segmentIndex - 1 : segmentIndex,
        );
      }

      if (nextIndexes.isNotEmpty) {
        nextShapes.add(shape.copyWith(segmentIndexes: nextIndexes));
      }
    }

    _shapes = nextShapes;
  }

  void _removeShapeAt(int removedShapeIndex) {
    if (removedShapeIndex < 0 || removedShapeIndex >= _shapes.length) {
      return;
    }

    final removedIndexes = _shapes[removedShapeIndex]
        .segmentIndexes
        .where((index) => index >= 0 && index < _wallSegments.length)
        .toSet();
    final oldToNewIndexes = <int, int>{};
    final nextWallSegments = <WallSegment>[];

    for (var oldIndex = 0; oldIndex < _wallSegments.length; oldIndex += 1) {
      if (removedIndexes.contains(oldIndex)) {
        continue;
      }
      oldToNewIndexes[oldIndex] = nextWallSegments.length;
      nextWallSegments.add(_wallSegments[oldIndex]);
    }

    final nextShapes = <GraphShape>[];
    for (var shapeIndex = 0; shapeIndex < _shapes.length; shapeIndex += 1) {
      if (shapeIndex == removedShapeIndex) {
        continue;
      }
      final nextIndexes = _shapes[shapeIndex]
          .segmentIndexes
          .map((index) => oldToNewIndexes[index])
          .whereType<int>()
          .toList(growable: false);
      if (nextIndexes.isNotEmpty) {
        nextShapes.add(
          _shapes[shapeIndex].copyWith(segmentIndexes: nextIndexes),
        );
      }
    }

    _wallSegments = nextWallSegments;
    _shapes = nextShapes;
  }

  void _duplicateShape(int shapeIndex, Offset duplicateOffset) {
    final shape = _shapes[shapeIndex];
    final newSegmentIndexes = <int>[];
    var nextWallSegments = <WallSegment>[..._wallSegments];

    for (final segmentIndex in shape.segmentIndexes) {
      if (segmentIndex < 0 || segmentIndex >= _wallSegments.length) {
        continue;
      }

      final segment = _wallSegments[segmentIndex];
      final duplicated = segment.copyWith(
        start: GraphPoint.fromOffset(segment.start.offset + duplicateOffset),
        end: GraphPoint.fromOffset(segment.end.offset + duplicateOffset),
        controlPoint: segment.controlPoint == null
            ? null
            : GraphPoint.fromOffset(
                segment.controlPoint!.offset + duplicateOffset,
              ),
      );

      newSegmentIndexes.add(nextWallSegments.length);
      nextWallSegments = <WallSegment>[...nextWallSegments, duplicated];
    }

    if (newSegmentIndexes.isEmpty) {
      return;
    }

    _wallSegments = nextWallSegments;
    _shapes = <GraphShape>[
      ..._shapes,
      shape.copyWith(
        name: '${shape.name} Copy',
        segmentIndexes: newSegmentIndexes,
      ),
    ];
    _selection = _Selection.shape(_shapes.length - 1);
    _canvasStatus = 'Shape duplicated';
  }

  Future<void> _confirmClearGraph() async {
    if (_wallSegments.isEmpty &&
        _annotations.isEmpty &&
        _shapes.isEmpty &&
        _freehandStrokes.isEmpty &&
        _activeWallStart == null) {
      _showCanvasMessage('Graph is already clear');
      return;
    }

    if (_hasLockedContent()) {
      _showCanvasMessage('Unlock layers before clearing graph');
      return;
    }

    final shouldClear = await showDialog<bool>(
      context: context,
      builder: (context) {
        return AlertDialog(
          title: const Text('Clear graph?'),
          content: const Text('This removes all wall segments and items.'),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('Clear Graph'),
            ),
          ],
        );
      },
    );

    if (!mounted || shouldClear != true) {
      return;
    }

    setState(() {
      _wallSegments = <WallSegment>[];
      _annotations = <GraphAnnotation>[];
      _shapes = <GraphShape>[];
      _freehandStrokes = <FreehandStroke>[];
      _undoStack.clear();
      _activeWallStart = null;
      _activePathStartPoint = null;
      _pendingCurveControlPoint = null;
      _previewSegment = null;
      _activePathStartSegmentIndex = null;
      _selection = null;
      _canvasStatus = 'Graph cleared';
    });
  }

  bool _hasLockedContent() {
    final structureLocked = _isLayerLocked(_GraphLayer.structure) &&
        (_wallSegments.isNotEmpty || _freehandStrokes.isNotEmpty);
    final shapesLocked = _isLayerLocked(_GraphLayer.shapes) &&
        _shapes.any((shape) => !_isTreatmentShape(shape));
    final inspectionsLocked = _isLayerLocked(_GraphLayer.inspections) &&
        _annotations.any(
          (annotation) =>
              _layerForAnnotation(annotation) == _GraphLayer.inspections,
        );
    final treatmentLocked = _isLayerLocked(_GraphLayer.treatment) &&
        (_annotations.any(
              (annotation) =>
                  _layerForAnnotation(annotation) == _GraphLayer.treatment,
            ) ||
            _shapes.any(_isTreatmentShape));
    final photosLocked = _isLayerLocked(_GraphLayer.photos) &&
        _annotations.any(
          (annotation) => annotation.kind == GraphAnnotationKind.photo,
        );

    return structureLocked ||
        shapesLocked ||
        inspectionsLocked ||
        treatmentLocked ||
        photosLocked;
  }

  // Notification durations (item 12 of the production pass): short
  // transient hints (locked layers, nothing selected, etc.) are
  // informational; explicit success/warning/error messages get their own
  // longer, more deliberate durations so a technician has time to actually
  // read them, and warning/error toasts stay on screen long enough (and
  // offer a manual close) that a real failure never flashes by unnoticed.
  static const Duration _infoMessageDuration = Duration(seconds: 5);
  static const Duration _successMessageDuration = Duration(seconds: 4);
  static const Duration _warningMessageDuration = Duration(seconds: 7);
  static const Duration _errorMessageDuration = Duration(seconds: 8);

  void _showCanvasMessage(
    String message, {
    Duration? duration,
    _CanvasMessageSeverity severity = _CanvasMessageSeverity.info,
    SnackBarAction? action,
  }) {
    setState(() {
      _canvasStatus = message;
    });

    final resolvedDuration = duration ??
        switch (severity) {
          _CanvasMessageSeverity.info => _infoMessageDuration,
          _CanvasMessageSeverity.success => _successMessageDuration,
          _CanvasMessageSeverity.warning => _warningMessageDuration,
          _CanvasMessageSeverity.error => _errorMessageDuration,
        };
    _canvasNoticeTimer?.cancel();
    setState(() {
      _canvasNotice = message;
      _canvasNoticeAction = action;
    });
    _canvasNoticeTimer = Timer(resolvedDuration, () {
      if (mounted) setState(() => _canvasNotice = null);
    });
  }

  Widget _buildCanvasNotice() => MaterialBanner(
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 80),
          child: SingleChildScrollView(
            child: Semantics(liveRegion: true, child: Text(_canvasNotice!)),
          ),
        ),
        actions: [
          if (_canvasNoticeAction != null)
            TextButton(
              onPressed: () {
                final action = _canvasNoticeAction!;
                _canvasNoticeTimer?.cancel();
                setState(() => _canvasNotice = null);
                action.onPressed();
              },
              child: Text(_canvasNoticeAction!.label),
            ),
          TextButton(
            onPressed: () {
              _canvasNoticeTimer?.cancel();
              setState(() => _canvasNotice = null);
            },
            child: const Text('Dismiss'),
          ),
        ],
      );

  SnackBarAction? _openCustomerFolderAction() {
    final customer = _document.customer;
    final url = _portalService.buildCustomerFolderUrl(
      billToNumber: customer.pestPacBillToNumber,
      locationNumber: customer.pestPacLocationNumber,
    );
    if (url == null) return null;
    return SnackBarAction(
      label: 'Open folder',
      onPressed: () => (widget.onPortalSignIn ?? openPortalSignIn)(url),
    );
  }

  void _toggleTraceLayer() {
    setState(() {
      final traceSettings =
          _layerSettings[_GraphLayer.trace] ?? const _LayerSettings();
      final nextVisible = !traceSettings.visible;
      _setLayerSettings(
        _GraphLayer.trace,
        traceSettings.copyWith(visible: nextVisible),
      );
      _canvasStatus = nextVisible ? 'Trace layer on' : 'Trace layer off';
    });
  }

  Future<void> _openTraceWorkspace({int? editIndex}) async {
    if (_isLayerLocked(_GraphLayer.trace)) {
      _showCanvasMessage('Trace layer is locked');
      return;
    }
    if (editIndex == null && _traces.isNotEmpty) {
      editIndex = await showModalBottomSheet<int>(
        context: context,
        showDragHandle: true,
        builder: (context) {
          final jobAddress = traceWorkspaceAddress(
            _traces,
            _document.customer.serviceAddress,
          );
          return SafeArea(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(context).height * 0.72,
              ),
              child: SingleChildScrollView(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Row(
                        children: [
                          Icon(Icons.satellite_alt_outlined),
                          SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Satellite traces',
                                  style: TextStyle(fontWeight: FontWeight.w800),
                                ),
                                SizedBox(height: 2),
                                Text(
                                  'Start another structure or refine a saved outline.',
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 18),
                      FilledButton.icon(
                        key: const ValueKey('new-trace-button'),
                        icon: const Icon(Icons.add),
                        label: const Text('New Trace'),
                        onPressed: () => Navigator.pop(context, -1),
                      ),
                      if (jobAddress.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 8, bottom: 6),
                          child: Text(
                            'Opens at $jobAddress',
                            textAlign: TextAlign.center,
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ),
                      const Divider(height: 28),
                      for (var index = 0; index < _traces.length; index += 1)
                        Card(
                          clipBehavior: Clip.antiAlias,
                          child: ListTile(
                            leading: const Icon(
                              Icons.edit_location_alt_outlined,
                            ),
                            title: Text(_traces[index].label),
                            subtitle: Text(
                              jobAddress.isEmpty
                                  ? 'Edit saved corner points'
                                  : 'Open at the job address and edit corner points',
                            ),
                            trailing: const Icon(
                              Icons.arrow_forward_ios,
                              size: 16,
                            ),
                            onTap: () => Navigator.pop(context, index),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      );
      if (!mounted || editIndex == null) return;
      if (editIndex == -1) editIndex = null;
    }
    final initialTrace = editIndex == null ? null : _traces[editIndex];
    // A map trace owns its geographic scale. Adopt it as the canvas scale only
    // for the first trace in an otherwise empty, default-scale document.
    final initializeCanvasCalibration = editIndex == null &&
        _traces.isEmpty &&
        _wallSegments.isEmpty &&
        _shapes.isEmpty &&
        _annotations.isEmpty &&
        _freehandStrokes.isEmpty &&
        _document.attachments.isEmpty &&
        _document.measurementCalibration.source ==
            MeasurementSource.legacyCanvasScale &&
        _document.measurementCalibration.status ==
            MeasurementAccuracyStatus.estimated &&
        _document.measurementCalibration.metersPerCanvasUnit ==
            MeasurementCalibration.legacy().metersPerCanvasUnit;
    final trace = await Navigator.push<TraceGeometry>(
      context,
      MaterialPageRoute(
        builder: (context) => TraceWorkspaceScreen(
          account: _cloudSession?.workspace.account,
          addressService: widget.traceAddressService,
          addressAttribution: widget.traceAddressAttribution,
          address: traceWorkspaceAddress(
            _traces,
            _document.customer.serviceAddress,
            editingTrace: initialTrace,
          ),
          canvasSize: _canvasSize,
          metersPerCanvasUnit:
              _document.measurementCalibration.metersPerCanvasUnit ??
                  0.3048 / 24,
          traceLabel:
              initialTrace?.label ?? 'Property Trace ${_traces.length + 1}',
          initialTrace: initialTrace,
        ),
      ),
    );
    if (!mounted ||
        trace == null ||
        _cloudSession?.workspace.account.active == false) {
      return;
    }
    _recordSnapshotUndo();
    setState(() {
      final nextTraces = <TraceGeometry>[..._traces];
      if (editIndex == null) {
        nextTraces.add(trace);
      } else {
        nextTraces[editIndex] = trace;
      }
      _document.replaceTraces(nextTraces);
      _setLayerSettings(_GraphLayer.trace, const _LayerSettings(visible: true));
      if (initializeCanvasCalibration) {
        _document.setMeasurementCalibration(
          MeasurementCalibration(
            source: MeasurementSource.mapGeodesic,
            status: MeasurementAccuracyStatus.estimated,
            metersPerCanvasUnit: trace.metersPerCanvasUnit,
            note: 'Measurements derived from geographic trace points',
          ),
        );
      }
      final traceIndex = editIndex ?? nextTraces.length - 1;
      _selection = _Selection.trace(traceIndex);
      _interaction.setSelected(_interactionReference(_selection!));
      _interaction.selectTool(CanvasTool.select);
      _setSidePanel(_SidePanelMode.properties);
      _canvasStatus = 'Satellite trace added at real-world scale';
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _fitTraceInViewport(trace);
    });
  }

  void _fitTraceInViewport(TraceGeometry trace, {Size? viewportSize}) {
    if (trace.canvasPoints.isEmpty) return;
    final viewportBox =
        _canvasViewportKey.currentContext?.findRenderObject() as RenderBox?;
    final size = viewportSize ?? viewportBox?.size;
    if (size == null || size.isEmpty) return;
    // Keep the edge footage labels and selected trace rotation handle inside
    // the viewport when a new or existing trace is fitted to the canvas.
    final canonicalBounds = (_compactEditor
            ? TracePresentation.bounds(_traces)
            : TracePresentation.paintedBounds(_traces)) ??
        TracePresentation.paintedBounds([trace])!;
    final bounds = Rect.fromPoints(
      _drawingScale.toDisplay(canonicalBounds.topLeft),
      _drawingScale.toDisplay(canonicalBounds.bottomRight),
    );
    final leftInset =
        widget.presentationMode || _compactEditor || _mainToolbarCollapsed
            ? 0.0
            : 120.0;
    final rightInset =
        widget.presentationMode || _compactEditor || _sidePanelMode == null
            ? 0.0
            : 280.0;
    final usable = Rect.fromLTWH(
      leftInset,
      0,
      math.max(1, size.width - leftInset - rightInset),
      size.height,
    );
    if (_compactEditor) {
      final fitted =
          EditorViewport.fit(bounds, _compactTraceFitRect(usable), padding: 0);
      _transformationController.value = fitted;
      _fittedViewport = fitted.clone();
      return;
    }
    const padding = 96.0;
    final scale = math
        .min(
          (usable.width - padding).clamp(1.0, double.infinity) /
              math.max(bounds.width, 1),
          (usable.height - padding).clamp(1.0, double.infinity) /
              math.max(bounds.height, 1),
        )
        .clamp(EditorViewport.minScale, 4.0);
    final viewportCenter = usable.center;
    final next = Matrix4.identity()
      ..setEntry(0, 0, scale)
      ..setEntry(1, 1, scale)
      ..setEntry(2, 2, scale)
      ..setEntry(0, 3, viewportCenter.dx - (bounds.center.dx * scale))
      ..setEntry(1, 3, viewportCenter.dy - (bounds.center.dy * scale));
    _transformationController.value = next;
    _fittedViewport = next.clone();
  }

  void _toggleLayerVisibility(_GraphLayer layer) {
    if (layer == _GraphLayer.trace) {
      _toggleTraceLayer();
      return;
    }

    setState(() {
      final current = _layerSettings[layer] ?? const _LayerSettings();
      final nextVisible = !current.visible;
      _setLayerSettings(layer, current.copyWith(visible: nextVisible));
      if (layer == _GraphLayer.structure) {
        final shapes =
            _layerSettings[_GraphLayer.shapes] ?? const _LayerSettings();
        _setLayerSettings(
          _GraphLayer.shapes,
          shapes.copyWith(visible: nextVisible),
        );
      }

      final selection = _selection;
      if (!nextVisible &&
          selection != null &&
          _selectionBelongsToLayer(selection, layer)) {
        _selection = null;
      }

      _canvasStatus =
          '${_layerLabel(layer)} layer ${nextVisible ? 'shown' : 'hidden'}';
    });
  }

  void _toggleLayerLock(_GraphLayer layer) {
    setState(() {
      final current = _layerSettings[layer] ?? const _LayerSettings();
      final nextLocked = !current.locked;
      _setLayerSettings(layer, current.copyWith(locked: nextLocked));
      if (layer == _GraphLayer.structure) {
        final shapes =
            _layerSettings[_GraphLayer.shapes] ?? const _LayerSettings();
        _setLayerSettings(
          _GraphLayer.shapes,
          shapes.copyWith(locked: nextLocked),
        );
      }
      _canvasStatus =
          '${_layerLabel(layer)} layer ${nextLocked ? 'locked' : 'unlocked'}';
    });
  }

  void _setLayerSettings(_GraphLayer layer, _LayerSettings settings) {
    _document.setLayer(
      layer.name,
      GraphLayerState(visible: settings.visible, locked: settings.locked),
    );
  }

  // Item 10 of the production pass: when a graph has already been saved
  // to Holloman Ops Brain, a subsequent Save must ask whether to
  // overwrite that existing file or save the changes as a new file,
  // rather than silently overwriting.
  bool _publicationInFlight = false;
  Future<bool> _handleGraphFileSaveTapped() async {
    if (_publicationInFlight) {
      _showCanvasMessage('A graph save is already in progress.');
      return false;
    }
    // Opening a device copy clears isDirty, even if it has never reached
    // Customer Files. Account drafts track edits separately from publication.
    final unchanged = !_document.isDirty && _cloudSession == null;
    if (unchanged && _portalService.isAvailable && _portalKey != null) {
      _showCanvasMessage(
        'Already saved to Ops Brain. No changes.',
        action: _openCustomerFolderAction(),
      );
      return false;
    }
    if (!unchanged && _portalKey != null) {
      final choice = await _confirmOverwriteOrSaveAsNew();
      if (choice == null ||
          choice == _SaveConflictChoice.cancel ||
          _publicationInFlight) {
        return false;
      }
      if (choice == _SaveConflictChoice.saveAsNew) {
        _replaceDocumentWithNewIdentity();
      }
    }
    return await _saveDocument();
  }

  Future<_SaveConflictChoice?> _confirmOverwriteOrSaveAsNew() {
    return showDialog<_SaveConflictChoice>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Save changes'),
        content: const Text(
          'This graph was already saved to Holloman Ops Brain. Overwrite '
          'the existing file with your changes, or save these changes as '
          'a brand new file instead?',
        ),
        actions: [
          TextButton(
            onPressed: () =>
                Navigator.of(context).pop(_SaveConflictChoice.cancel),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () =>
                Navigator.of(context).pop(_SaveConflictChoice.saveAsNew),
            child: const Text('Save As New'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.of(context).pop(_SaveConflictChoice.overwrite),
            child: const Text('Overwrite Existing'),
          ),
        ],
      ),
    );
  }

  // "Save As New" recovery (items 10/11 of the production pass): swaps in
  // a fresh GraphDocument.withNewIdentity() copy -- new id, new
  // created/updated timestamps -- and clears _portalKey so the next save
  // creates a brand new Ops Brain file instead of overwriting whatever is
  // (or isn't, in the renamed/missing-key recovery case) sitting at the
  // old key. The old document/listener are torn down cleanly.
  void _replaceDocumentWithNewIdentity() {
    final old = _document;
    old.removeListener(_handleDocumentChanged);
    _document = GraphDocument.withNewIdentity(old);
    _document.addListener(_handleDocumentChanged);
    old.dispose();
    _portalKey = null;
    _scheduleCloudCapture();
  }

  bool _isGraphNotFoundError(Object error) =>
      error.toString().contains('Saved graph not found.');

  void _showSaveLocationRequired() {
    _showCanvasMessage(
      'Saved on this device only. Choose an existing customer and '
      'location, then tap Save again.',
      severity: _CanvasMessageSeverity.warning,
      action: SnackBarAction(
        label: 'Edit info',
        onPressed: () => _editGraphInformation(
          resolutionWarning: 'Choose the location in Customer Files. '
              'Tap Save Changes, then save the drawing.',
        ),
      ),
    );
  }

  // Upload an untouched device drawing without rewriting it or pruning its
  // photos. Another tab may have saved a different version since we opened it.
  Future<_DeviceCopy> _checkDeviceCopy() async {
    final stored = await _repository.loadGraph(_document.id);
    if (stored == null) return _DeviceCopy.missing;
    try {
      if (!mounted || _document.isDirty) return _DeviceCopy.changed;
      if (jsonEncode(stored.toJson()) == jsonEncode(_document.toJson())) {
        return _DeviceCopy.unchanged;
      }
      // Older documents can acquire generated annotation IDs on each load.
      final source = _document.serializationState;
      if (_document.revision == 0 &&
          source.isNotEmpty &&
          jsonEncode(source) == jsonEncode(stored.serializationState)) {
        return _DeviceCopy.unchanged;
      }
      return _DeviceCopy.changed;
    } finally {
      if (!identical(stored, _document)) stored.dispose();
    }
  }

  void _removeUnreferencedAttachments() {
    final referencedAttachmentIds =
        _annotations.expand((annotation) => annotation.attachmentIds).toSet();
    final retainedAttachments = _document.attachments
        .where(
          (attachment) => referencedAttachmentIds.contains(attachment.id),
        )
        .toList();
    for (final attachment in _document.attachments) {
      if (!referencedAttachmentIds.contains(attachment.id)) {
        _pendingPhotoBlobs.remove(attachment.blobKey);
        _pendingPhotoBlobs.remove(attachment.thumbnailKey);
        _deletedPhotoBlobKeys
          ..add(attachment.blobKey)
          ..add(attachment.thumbnailKey);
      }
    }
    if (retainedAttachments.length != _document.attachments.length) {
      _document.replaceAttachments(retainedAttachments);
    }
  }

  Future<bool> _saveDocument() async {
    if (_publicationInFlight) {
      _showCanvasMessage('A graph save is already in progress.');
      return false;
    }
    _publicationInFlight = true;
    GraphDocument? publishingDocument;
    String? publishingState;
    GraphDraftEditorSession? publishingSession;
    var savedOnDevice = false;
    try {
      if (_cloudSession?.workspace.account.active == false) {
        throw StateError(
            'Sign in to the original account to publish this graph.');
      }
      final firstUpload = _portalService.isAvailable &&
          _portalKey == null &&
          _cloudSession == null;
      if (!_document.isDirty &&
          _cloudSession == null &&
          (firstUpload || !_portalService.isAvailable)) {
        final copy = await _checkDeviceCopy();
        if (!mounted) return false;
        if (copy == _DeviceCopy.changed) {
          _showCanvasMessage(
            _document.isDirty
                ? 'The drawing changed during Save. Tap Save again.'
                : 'This drawing changed on this device. Reopen it before saving.',
            severity: _CanvasMessageSeverity.warning,
          );
          return false;
        }
        savedOnDevice = copy == _DeviceCopy.unchanged;
        if (savedOnDevice && !_portalService.isAvailable) {
          _showCanvasMessage('Already saved on this device. No changes.');
          return false;
        }
      }
      if (!savedOnDevice) _removeUnreferencedAttachments();
      publishingState = jsonEncode(_document.toJson());
      publishingDocument = GraphDocument.fromJson(
          (jsonDecode(publishingState) as Map).cast<String, Object?>());
      final portalBlobs = _portalService.isAvailable
          ? await _collectPortalBlobs(publishingDocument)
          : const <String, Uint8List>{};
      if (!savedOnDevice) {
        await _repository.saveGraph(
          _document,
          blobs: _pendingPhotoBlobs,
          deletedBlobKeys: _deletedPhotoBlobKeys,
        );
        savedOnDevice = true;
      }
      if (_cloudSession?.workspace.account.active == false) {
        throw StateError(
            'Sign in to the original account to publish this graph.');
      }
      publishingSession = _cloudSession;
      PortalUploadResult? portalResult;
      var recoveredAsNew = false;
      if (_portalService.isAvailable) {
        final customer = publishingDocument.customer;
        if (firstUpload &&
            (customer.pestPacBillToNumber.trim().isEmpty ||
                customer.pestPacLocationNumber.trim().isEmpty)) {
          if (mounted) _showSaveLocationRequired();
          return false;
        }
        if (portalBlobs == null) {
          if (!mounted) return false;
          _showCanvasMessage(
            'A photo is missing on this device. Check the original photo '
            'before saving to Ops Brain.',
            severity: _CanvasMessageSeverity.error,
          );
          return false;
        }
        try {
          portalResult = await _portalService.saveGraph(
            publishingDocument,
            portalBlobs,
            existingKey: _portalKey,
          );
        } catch (error) {
          // Item 11: the Ops Brain graph this document was previously
          // saved as may have been renamed or deleted out from under this
          // session. Recover by saving as a brand new file -- never guess
          // a renamed key by filename similarity.
          if (_portalKey != null && _isGraphNotFoundError(error)) {
            _replaceDocumentWithNewIdentity();
            publishingDocument.dispose();
            publishingState = jsonEncode(_document.toJson());
            publishingDocument = GraphDocument.fromJson(
                (jsonDecode(publishingState) as Map).cast<String, Object?>());
            if (_repository is GraphDraftEditorRepository) {
              await _repository.ensureSession(
                _document,
                blobs: _pendingPhotoBlobs,
              );
              await _repository.flushCurrent();
              if (_repository.session.hasUnpersistedEdits) {
                throw StateError('Recovery could not be saved on this device.');
              }
              if (!_repository.session.workspace.account.active) {
                throw StateError(
                    'Sign in to the original account to publish this graph.');
              }
            }
            publishingSession = _cloudSession;
            portalResult = await _portalService.saveGraph(
              publishingDocument,
              portalBlobs,
              existingKey: null,
            );
            recoveredAsNew = true;
          } else {
            rethrow;
          }
        }
      }
      if (portalResult != null && portalResult.key.trim().isEmpty) {
        throw const FormatException('Ops Brain did not return a file key.');
      }
      if (portalResult != null && publishingSession != null) {
        await publishingSession.updatePortalKey(portalResult.key);
      }
      if (!mounted || _document.id != publishingDocument.id) return false;
      final unchanged = jsonEncode(_document.toJson()) == publishingState;
      setState(() {
        if (portalResult != null) {
          _portalKey = portalResult.key;
        }
        if (unchanged) {
          _document.markClean();
          _pendingPhotoBlobs.clear();
          _deletedPhotoBlobKeys.clear();
        }
        _canvasStatus = portalResult?.message ?? 'Saved on this device';
      });
      if (portalResult != null) notifySalesBrainGraphSaved(portalResult.key);
      if (recoveredAsNew) {
        _showCanvasMessage(
          'The previously saved file could not be found in Holloman Ops '
          'Brain (it may have been renamed or removed) -- saved your '
          'changes as a new file instead.',
          severity: _CanvasMessageSeverity.warning,
          action: _openCustomerFolderAction(),
        );
      } else if (firstUpload && portalResult != null) {
        final customer = publishingDocument.customer;
        _showCanvasMessage(
          'Saved to Ops Brain for Bill-To ${customer.pestPacBillToNumber}, '
          'Location ${customer.pestPacLocationNumber}.',
          severity: _CanvasMessageSeverity.success,
          action: _openCustomerFolderAction(),
        );
      } else {
        _showCanvasMessage(
          portalResult?.message ?? 'Graph saved on this device',
          severity: _CanvasMessageSeverity.success,
          action: portalResult == null ? null : _openCustomerFolderAction(),
        );
      }
      return true;
    } catch (error) {
      if (!mounted) return false;
      if (error is PortalAuthenticationException) {
        await showDialog<void>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text('Sign in to save online'),
            content: Text(
              '${savedOnDevice ? 'Your graph is saved on this device. ' : ''}'
              'Sign in to Holloman Ops Brain in a separate tab, then return '
              'to this graph and choose Save again. Keep this graph tab open '
              'to preserve your current drawing and photos.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: const Text('Keep editing'),
              ),
              FilledButton(
                onPressed: () {
                  (widget.onPortalSignIn ?? openPortalSignIn)(error.signInUrl);
                  Navigator.of(dialogContext).pop();
                },
                child: const Text('Sign in in new tab'),
              ),
            ],
          ),
        );
        return false;
      }
      if (savedOnDevice && _portalKey == null && _cloudSession == null) {
        final reason = error is ClientException || error is FormatException
            ? 'Ops Brain did not confirm the save.'
            : error.toString().replaceFirst(RegExp(r'^Exception: '), '');
        // Ops Brain returns a message when both numbers are present but the
        // pair no longer resolves. Retrying those same numbers cannot help.
        if (reason ==
            'Choose an existing customer location before saving '
                'the graph online.') {
          _showSaveLocationRequired();
          return false;
        }
        _showCanvasMessage(
          'Saved on this device. $reason',
          severity: _CanvasMessageSeverity.error,
          action: SnackBarAction(
            label: 'Retry save',
            onPressed: _handleGraphFileSaveTapped,
          ),
        );
      } else {
        _showCanvasMessage(
          'Graph could not be saved: $error',
          severity: _CanvasMessageSeverity.error,
        );
      }
      return false;
    } finally {
      publishingDocument?.dispose();
      _publicationInFlight = false;
    }
  }

  // "Save & Open Inspection Workflow" (item 14 of the production pass):
  // saves the current graph to Holloman Ops Brain (reusing the same dirty
  // guard / overwrite-or-save-as-new / 404-recovery logic as a normal
  // Save), then navigates the top-level browser to Sales Brain with the
  // saved graph's billTo/location/key so a human can review and create
  // the report there. Never generates or sends a report on its own.
  Future<void> _saveAndCreateSalesBrainReport() async {
    if (!_portalService.isAvailable) {
      _showCanvasMessage(
        'Opening the inspection workflow is available when BugManGraphs '
        'is opened through Holloman Ops Brain',
        severity: _CanvasMessageSeverity.warning,
      );
      return;
    }
    final customer = _document.customer;
    if (customer.pestPacBillToNumber.trim().isEmpty ||
        customer.pestPacLocationNumber.trim().isEmpty) {
      _showCanvasMessage(
        'This graph needs a customer with a Bill-To and Location before '
        'opening the inspection workflow',
        severity: _CanvasMessageSeverity.warning,
      );
      return;
    }
    if (_portalKey == null) {
      // Never saved to Ops Brain before -- always save regardless of the
      // dirty flag, since "no changes yet" still means "not saved yet".
      if (!await _saveDocument()) return;
    } else if (_document.isDirty) {
      final choice = await _confirmOverwriteOrSaveAsNew();
      if (choice == null || choice == _SaveConflictChoice.cancel) return;
      if (choice == _SaveConflictChoice.saveAsNew) {
        _replaceDocumentWithNewIdentity();
      }
      if (!await _saveDocument()) return;
    }
    final url = _portalService.buildSalesBrainReportUrl(
      billToNumber: customer.pestPacBillToNumber,
      locationNumber: customer.pestPacLocationNumber,
      graphKey: _portalKey!,
    );
    if (url == null) {
      _showCanvasMessage(
        'The inspection workflow is not reachable from this session',
        severity: _CanvasMessageSeverity.error,
      );
      return;
    }
    navigateToSalesBrainReport(url);
  }

  // Each export first saves the editable graph, then saves the rendered PDF
  // or PNG in the same customer BugManGraphs folder. If the graph save
  // fails, stop before creating an export without its matching graph file.
  Future<void> _exportGraphToOpsBrain(GraphFileKind kind) async {
    if (!_portalService.isAvailable) {
      _showCanvasMessage(
        'Exporting PDF/PNG files to Holloman Ops Brain is available when '
        'BugManGraphs is opened through Holloman Ops Brain',
        severity: _CanvasMessageSeverity.warning,
      );
      return;
    }
    if (!await _saveDocument()) return;
    await _saveExportToOpsBrain(kind);
  }

  // The second export step uploads the rendered file after its editable
  // graph has been safely saved by _exportGraphToOpsBrain().
  Future<void> _saveExportToOpsBrain(GraphFileKind kind) async {
    if (!_portalService.isAvailable) {
      _showCanvasMessage(
        'Saving PDF/PNG files to Holloman Ops Brain is available when '
        'BugManGraphs is opened through Holloman Ops Brain',
        severity: _CanvasMessageSeverity.warning,
      );
      return;
    }
    final kindLabel = kind == GraphFileKind.pdfExport ? 'PDF' : 'PNG';
    try {
      final bytes = await _renderExportBytes(kind);
      if (bytes == null || !mounted) return;
      final fileName = buildGraphFileName(
        _document.customer,
        _document.createdAt,
        kind,
      );
      final result = await _portalService.uploadGraphExport(
        customer: _document.customer,
        fileName: fileName,
        bytes: bytes,
        contentType:
            kind == GraphFileKind.pdfExport ? 'application/pdf' : 'image/png',
        graphCreatedAt: _document.createdAt,
      );
      if (!mounted) return;
      setState(() => _canvasStatus = result.message);
      _showCanvasMessage(
        result.message,
        severity: _CanvasMessageSeverity.success,
        action: _openCustomerFolderAction(),
      );
    } catch (error) {
      if (!mounted) return;
      _showCanvasMessage(
        '$kindLabel file could not be saved to Holloman Ops Brain: $error',
        severity: _CanvasMessageSeverity.error,
      );
    }
  }

  // "Copy Structure to New Graph" (item 7 of the production pass): starts
  // a brand new, separately-saved graph that reuses only this graph's
  // structural wall/shape geometry. Nothing about the currently open
  // document -- in memory or already saved to Ops Brain -- is modified.
  Future<void> _openIndependentAccountGraph(GraphDocument document) async {
    final blobs = <String, Uint8List>{};
    for (final attachment in document.attachments) {
      for (final key in [
        attachment.blobKey,
        if (attachment.thumbnailKey.isNotEmpty) attachment.thumbnailKey,
      ]) {
        final bytes =
            _pendingPhotoBlobs[key] ?? await _repository.loadBlob(key);
        if (bytes != null) blobs[key] = bytes;
      }
    }
    if (mounted) await widget.onCreateAccountGraph!(document, blobs);
  }

  Future<void> _newGraphWithExistingStructure() async {
    if (_wallSegments.isEmpty && _shapes.isEmpty) {
      _showCanvasMessage(
        'Nothing to duplicate yet -- draw some structure first',
        severity: _CanvasMessageSeverity.warning,
      );
      return;
    }

    final shouldCreate = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Start new graph with existing structure?'),
        content: const Text(
          'This opens a brand new graph that reuses the wall segments and '
          'shapes already drawn here. Markers, notes, photos, traces, and '
          'measurement calibration are not carried over, and this graph '
          'itself will not be changed or overwritten.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Start New Graph'),
          ),
        ],
      ),
    );

    if (!mounted || shouldCreate != true) {
      return;
    }

    _canvasNoticeTimer?.cancel();
    setState(() => _canvasNotice = null);
    final newDocument = GraphDocument.duplicateStructureFrom(_document);
    if (widget.onCreateAccountGraph != null) {
      await _openIndependentAccountGraph(newDocument);
      return;
    }
    final parentSession = _cloudSession;
    final childSession = parentSession == null
        ? null
        : await parentSession.workspace.create(
            newDocument,
            author: parentSession.workspace.directory?.authors
                .where(
                  (author) =>
                      author.id ==
                      parentSession.workspace.directory!.defaultAuthorId,
                )
                .firstOrNull,
          );
    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (context) => childSession != null
            ? GraphDraftEditorScreen(
                session: childSession,
                portalService: _portalService,
              )
            : GraphCanvasScreen(
                document: newDocument,
                fitToContentOnOpen: true,
                repository: _repository,
                photoPicker: _photoPicker,
                portalService: _portalService,
                markerDefaultsStore: _markerDefaultsStore,
              ),
      ),
    );
  }

  void _completeCallout(GraphPoint tip, Offset boxCenter, _CalloutKind kind) {
    final layer = kind == _CalloutKind.treatment
        ? _GraphLayer.treatment
        : _GraphLayer.inspections;
    if (_isLayerLocked(layer)) {
      _showCanvasMessage(
        kind == _CalloutKind.treatment
            ? 'Treatment Markers layer is locked'
            : 'Inspections layer is locked',
      );
      return;
    }
    final isTreatment = kind == _CalloutKind.treatment;
    final annotation = GraphAnnotation(
      kind: isTreatment ? GraphAnnotationKind.marker : GraphAnnotationKind.text,
      point: GraphPoint.fromOffset(boxCenter),
      label: '',
      note: '',
      markerType:
          isTreatment ? GraphMarkerType.treatmentNote : GraphMarkerType.damage,
      color: isTreatment ? GraphMarkerType.treatmentNote.defaultColor : null,
      size: isTreatment
          ? _markerDefaultsFor(GraphMarkerType.treatmentNote).size
          : 1,
      fontSize: isTreatment ? 16 : _defaultTextFontSize,
      bold: isTreatment ? true : _defaultTextBold,
      textColor: isTreatment ? Colors.black : _defaultTextColor,
      backgroundColor:
          isTreatment ? const Color(0xFF245BDB) : _defaultTextBackground,
      borderColor: isTreatment ? Colors.black : _defaultTextBorder,
      extraProperties: {'calloutTipX': tip.x, 'calloutTipY': tip.y},
    );
    final index = _annotations.length;
    setState(() {
      _annotations = [..._annotations, annotation];
      _selection = _Selection.annotation(index);
      _interaction.setSelected(_interactionReference(_selection!));
      _canvasStatus = 'Type the callout on the graph';
    });
    _beginInlineTextEditing(index, isNew: true);
  }

  void _editTreatmentCallout(int index) {
    if (index < 0 || index >= _annotations.length) return;
    _beginInlineTextEditing(index);
  }

  Future<Map<String, Uint8List>?> _collectPortalBlobs(
    GraphDocument document,
  ) async {
    final ids = document.attachments.map((attachment) => attachment.id).toSet();
    if (document.annotations
        .expand((annotation) => annotation.attachmentIds)
        .any((id) => !ids.contains(id))) {
      return null;
    }
    final blobs = <String, Uint8List>{};
    final blobKeys = <String>{
      for (final attachment in document.attachments) attachment.blobKey,
      for (final attachment in document.attachments)
        if (attachment.thumbnailKey.isNotEmpty) attachment.thumbnailKey,
    };
    for (final key in blobKeys) {
      final bytes = _pendingPhotoBlobs[key] ?? await _repository.loadBlob(key);
      if (bytes == null || bytes.isEmpty) return null;
      blobs[key] = bytes;
    }
    return blobs;
  }

  Future<void> _addPhotoMarker(GraphPoint point) async {
    final source = await showModalBottomSheet<_PhotoSource>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Wrap(
          children: [
            const ListTile(
              title: Text('Add photos'),
              subtitle: Text('Multiple images can be attached to one pin.'),
            ),
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: const Text('Choose Photos or Files'),
              subtitle: const Text('Select one or more images'),
              onTap: () => Navigator.pop(context, _PhotoSource.files),
            ),
            ListTile(
              leading: const Icon(Icons.photo_camera_outlined),
              title: const Text('Take Photo'),
              onTap: () => Navigator.pop(context, _PhotoSource.camera),
            ),
            ListTile(
              leading: const Icon(Icons.close),
              title: const Text('Cancel'),
              onTap: () => Navigator.pop(context),
            ),
          ],
        ),
      ),
    );
    if (!mounted || source == null) return;

    try {
      late final List<PickedGraphPhoto> picked;
      if (source == _PhotoSource.files) {
        picked = await _photoPicker.chooseMultiple();
      } else {
        final captured = await _photoPicker.capture();
        picked = captured == null ? <PickedGraphPhoto>[] : [captured];
      }
      if (!mounted || picked.isEmpty) return;

      final annotationId = newGraphId();
      final photoNumber = _document.nextPhotoNumber;
      final optimized = <OptimizedGraphPhoto>[];
      for (var index = 0; index < picked.length; index += 1) {
        final photo = picked[index];
        setState(() {
          _canvasStatus = 'Optimizing photo ${index + 1} of ${picked.length}…';
        });
        optimized.add(
          await optimizeGraphPhotoAsync(
            source: photo,
            annotationId: annotationId,
            attachmentId: newGraphId(),
            referenceLabel: '$photoNumber${_photoLetter(index)}',
          ),
        );
      }
      if (!mounted) return;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(
            optimized.length == 1
                ? 'Add this photo?'
                : 'Add ${optimized.length} photos?',
          ),
          content: SizedBox(
            width: 520,
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final photo in optimized)
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: Image.memory(
                      photo.thumbnailBytes,
                      width: 112,
                      height: 84,
                      fit: BoxFit.cover,
                    ),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Add to Graph'),
            ),
          ],
        ),
      );
      if (!mounted || confirmed != true) return;

      _document.reservePhotoNumber();
      final attachments = optimized.map((item) => item.attachment).toList();
      final annotation = GraphAnnotation(
        id: annotationId,
        kind: GraphAnnotationKind.photo,
        point: point,
        label: '$photoNumber',
        markerType: GraphMarkerType.camera,
        attachmentIds: attachments.map((item) => item.id).toList(),
      );
      setState(() {
        _annotations = [..._annotations, annotation];
        _document.replaceAttachments([
          ..._document.attachments,
          ...attachments,
        ]);
        for (final photo in optimized) {
          _pendingPhotoBlobs[photo.attachment.blobKey] = photo.bytes;
          _pendingPhotoBlobs[photo.attachment.thumbnailKey] =
              photo.thumbnailBytes;
        }
        _undoStack.add(const _UndoEntry(_UndoKind.annotation));
        _canvasStatus =
            '${optimized.length} photo(s) added at pin $photoNumber';
      });
    } catch (error) {
      if (mounted) {
        _showCanvasMessage(
          'Photos could not be added: $error',
          severity: _CanvasMessageSeverity.error,
        );
      }
    }
  }

  Future<void> _showPhotoGallery(GraphAnnotation annotation) async {
    final attachmentIds = annotation.attachmentIds.toSet();
    final attachments = _document.attachments
        .where((attachment) => attachmentIds.contains(attachment.id))
        .toList(growable: false);
    if (attachments.isEmpty) {
      _showCanvasMessage('No photos are attached to this pin');
      return;
    }

    final photos = <({GraphAttachment attachment, Uint8List? bytes})>[];
    for (final attachment in attachments) {
      final bytes = _pendingPhotoBlobs[attachment.blobKey] ??
          await _repository.loadBlob(attachment.blobKey);
      photos.add((attachment: attachment, bytes: bytes));
    }
    if (!mounted) return;

    await showDialog<void>(
      context: context,
      builder: (context) => Dialog(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760, maxHeight: 720),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 12, 8, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        attachments.length == 1
                            ? 'Photo attachment'
                            : '${attachments.length} photo attachments',
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                    ),
                    IconButton(
                      tooltip: 'Close photos',
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Flexible(
                child: ListView.separated(
                  padding: const EdgeInsets.all(16),
                  itemCount: photos.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 16),
                  itemBuilder: (context, index) {
                    final photo = photos[index];
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Text(
                              photo.attachment.referenceLabel,
                              style: Theme.of(context)
                                  .textTheme
                                  .titleSmall
                                  ?.copyWith(fontWeight: FontWeight.bold),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                photo.attachment.name,
                                style: Theme.of(context).textTheme.titleSmall,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        if (photo.bytes case final bytes?)
                          ClipRRect(
                            borderRadius: BorderRadius.circular(10),
                            child: Image.memory(
                              bytes,
                              fit: BoxFit.contain,
                              errorBuilder: (_, __, ___) => const Padding(
                                padding: EdgeInsets.all(24),
                                child: Text(
                                  'This photo could not be displayed.',
                                ),
                              ),
                            ),
                          )
                        else
                          const Padding(
                            padding: EdgeInsets.all(24),
                            child: Text('This photo is no longer available.'),
                          ),
                      ],
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _photoLetter(int index) {
    var value = index + 1;
    final letters = <int>[];
    while (value > 0) {
      value -= 1;
      letters.add(97 + (value % 26));
      value ~/= 26;
    }
    return String.fromCharCodes(letters.reversed);
  }

  void _setSidePanel(_SidePanelMode? mode) {
    _sidePanelMode = mode;
    if (_compactEditor && mode != null) _mainToolbarCollapsed = true;
  }

  void _showMainToolbar() => setState(() {
    if (_compactEditor) _setSidePanel(null);
    _mainToolbarCollapsed = false;
  });

  Widget _compactPanelHeader(
    String title, {
    required VoidCallback onHide,
    required String hideTooltip,
    bool dark = false,
  }) {
    final foreground = dark ? Colors.white : const Color(0xFF353036);
    final narrow = MediaQuery.orientationOf(context) == Orientation.landscape;
    return SizedBox(
      height: 48,
      child: Row(
        children: [
          Expanded(
            child: PopupMenuButton<String>(
              tooltip: 'Switch editor panel',
              onSelected: (value) {
                if (value == 'fit') {
                  _fitDrawing();
                  return;
                }
                if (value == 'undo') {
                  _undoLastAction();
                  return;
                }
                if (value == 'redo') {
                  _redoLastAction();
                  return;
                }
                if (value == 'cancel') {
                  _cancelActiveDrawing();
                  return;
                }
                if (value != 'Properties') {
                  FocusManager.instance.primaryFocus?.unfocus();
                }
                if (value == 'Tools') {
                  _showMainToolbar();
                } else {
                  setState(
                    () => _setSidePanel(
                      value == 'Properties'
                          ? _SidePanelMode.properties
                          : _SidePanelMode.layers,
                    ),
                  );
                }
              },
              itemBuilder: (context) => [
                for (final panel in ['Tools', 'Properties', 'Layers'])
                  CheckedPopupMenuItem(
                    value: panel,
                    checked: title == panel,
                    child: Text(panel),
                  ),
                const PopupMenuDivider(),
                const PopupMenuItem(value: 'fit', child: Text('Fit drawing')),
                PopupMenuItem(
                  value: 'undo',
                  enabled: _undoStack.isNotEmpty || _activeWallStart != null,
                  child: const Text('Undo'),
                ),
                PopupMenuItem(
                  value: 'redo',
                  enabled: _redoStack.isNotEmpty,
                  child: const Text('Redo'),
                ),
                if (_drawingActive)
                  const PopupMenuItem(
                    value: 'cancel',
                    child: Text('Cancel drawing'),
                  ),
              ],
              child: SizedBox(
                height: 44,
                child: Row(
                  children: [
                    Flexible(
                      child: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          color: foreground,
                        ),
                      ),
                    ),
                    Icon(Icons.arrow_drop_down, color: foreground, size: 20),
                  ],
                ),
              ),
            ),
          ),
          if (_drawingActive) ...[
            if (!narrow)
              IconButton(
                tooltip: 'Cancel drawing',
                constraints: const BoxConstraints.tightFor(
                  width: 44,
                  height: 44,
                ),
                padding: EdgeInsets.zero,
                color: foreground,
                onPressed: _cancelActiveDrawing,
                icon: const Icon(Icons.close, size: 22),
              ),
            IconButton(
              tooltip: 'Finish drawing',
              constraints: const BoxConstraints.tightFor(width: 44, height: 44),
              padding: EdgeInsets.zero,
              color: foreground,
              onPressed: _finishWallPath,
              icon: const Icon(Icons.check, size: 22),
            ),
          ] else
            IconButton(
              tooltip: _selectedTool == CanvasTool.pan
                  ? 'Select (V)'
                  : 'Pan (H)',
              constraints: const BoxConstraints.tightFor(width: 44, height: 44),
              padding: EdgeInsets.zero,
              onPressed: () {
                _selectTool(
                  _selectedTool == CanvasTool.pan
                      ? CanvasTool.select
                      : CanvasTool.pan,
                );
                if (!_mainToolbarCollapsed) {
                  setState(() => _mainToolbarCollapsed = true);
                }
              },
              color: foreground,
              icon: Icon(
                _selectedTool == CanvasTool.pan
                    ? Icons.near_me_outlined
                    : Icons.pan_tool_outlined,
                size: 22,
              ),
            ),
          Tooltip(
            message: hideTooltip,
            child: OutlinedButton.icon(
              onPressed: () {
                FocusManager.instance.primaryFocus?.unfocus();
                onHide();
              },
              style: OutlinedButton.styleFrom(
                backgroundColor: Colors.white,
                foregroundColor: Theme.of(context).colorScheme.primary,
                minimumSize: const Size(80, 44),
                padding: const EdgeInsets.symmetric(horizontal: 10),
                visualDensity: VisualDensity.standard,
              ),
              icon: const Icon(Icons.close, size: 20),
              label: const Text('Hide'),
            ),
          ),
        ],
      ),
    );
  }
  void _togglePropertiesCollapsed() {
    setState(() {
      _setSidePanel(
        _sidePanelMode == _SidePanelMode.properties
            ? null
            : _SidePanelMode.properties,
      );
      _canvasStatus = _sidePanelMode == null
          ? 'Properties collapsed'
          : 'Properties shown';
    });
  }

  void _toggleLayersPanel() {
    setState(() {
      _setSidePanel(
        _sidePanelMode == _SidePanelMode.layers ? null : _SidePanelMode.layers,
      );
      _canvasStatus = _sidePanelMode == null
          ? 'Layers collapsed'
          : 'Layers shown';
    });
  }

  void _toggleLayersCollapsed() {
    setState(() {
      _layersCollapsed = !_layersCollapsed;
      _canvasStatus = _layersCollapsed ? 'Layers collapsed' : 'Layers shown';
    });
  }

  bool _selectionBelongsToLayer(_Selection selection, _GraphLayer layer) {
    if (selection.kind == _SelectionKind.annotation &&
        (selection.index < 0 || selection.index >= _annotations.length)) {
      return false;
    }

    return _layerForSelection(selection) == layer;
  }

  String _layerLabel(_GraphLayer layer) {
    return switch (layer) {
      _GraphLayer.structure => 'Building Structure',
      _GraphLayer.shapes => 'Shapes',
      _GraphLayer.inspections => 'Inspections',
      _GraphLayer.treatment => 'Treatment',
      _GraphLayer.photos => 'Photos',
      _GraphLayer.trace => 'Trace',
    };
  }

  List<WallSegment> get _previewShapeSegments {
    final start = _shapeDrawStart;
    final current = _shapeDrawCurrent;
    if (start == null ||
        current == null ||
        !(_isPresetShapeTool(_selectedTool) || _canDragStructure) ||
        _pointerTravel <= _tapMovementLimit) {
      return const <WallSegment>[];
    }

    final rawRect = _rectFromDrag(
      start,
      current,
      forceSquare: _selectedTool == CanvasTool.square ||
          _selectedTool == CanvasTool.circle,
    );
    final rect = _normalizeMinimumRect(rawRect);
    return _segmentsForPresetShapeTool(_selectedTool, rect);
  }

  GraphShape? get _previewShape {
    final segments = _previewShapeSegments;
    if (segments.isEmpty) {
      return null;
    }

    return GraphShape(
      name: _canDragStructure
          ? '${MeasurementFormat.linearFeet(segments[0].lengthFeet)} × ${MeasurementFormat.linearFeet(segments[1].lengthFeet)}'
          : _defaultShapeName(_selectedTool),
      segmentIndexes: [for (var i = 0; i < segments.length; i += 1) i],
      fillColor: _currentShapeFillColor,
      fillOpacity: _currentShapeFillOpacity,
      borderColor: _currentShapeBorderColor,
      borderWidth: _currentShapeBorderWidth,
      pattern: _currentShapePattern,
      closed: true,
      rotationDegrees: 0,
      preset: _selectedDrawingPreset,
    );
  }

  Future<void> _editGraphInformation({String? resolutionWarning}) async {
    final customer = _document.customer;
    final initial = Job(
      id: _document.id,
      customerName: customer.name,
      serviceAddress: customer.serviceAddress,
      pestPacLocationNumber: customer.pestPacLocationNumber,
      pestPacBillToNumber: customer.pestPacBillToNumber,
      serviceType: customer.serviceType,
      createdBy: customer.createdBy,
      createdDate: _document.createdAt,
      intakeDetails: customer.intakeDetails,
    );
    GraphDraftAuthor? changedCreator;
    final cloud = _cloudSession;
    final edited = await showDialog<Job>(
      context: context,
      builder: (context) => Dialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 24),
        child: SizedBox(
          width: 720,
          height: MediaQuery.sizeOf(context).height * 0.86,
          child: NewJobScreen(
            initialJob: initial,
            resolutionWarning: resolutionWarning,
            editOnly: true,
            asDialog: true,
            onCreateJob: (_) {},
            cloudCreatorMode: cloud != null,
            cloudAuthors: cloud?.workspace.directory,
            cloudHistoricalAuthor: cloud?.displayedAuthor,
            cloudInitialAuthorId: cloud?.displayedAuthor?.id,
            onCloudAuthorChanged: (a) => changedCreator = a,
          ),
        ),
      ),
    );
    if (!mounted || edited == null) return;
    if (changedCreator != null) cloud?.selectAuthor(changedCreator!);
    setState(() {
      _document.updateJob(edited);
      _canvasStatus = 'Graph information updated';
    });
  }

  // Prepare afresh for each panel: failed attempts and presentation changes
  // must never reuse a previous render. The dialog keeps its own active future.
  Future<PreparedGraphExport?> _prepareFileHandoff(GraphFileKind kind) async {
    final revision = _fileRevision;
    final name = buildGraphFileName(
      _document.customer,
      _document.createdAt,
      kind,
    );
    final bytes = await _renderExportBytes(kind);
    if (bytes == null || !mounted || revision != _fileRevision) return null;
    return PreparedGraphExport(
      _fileHandoff.prepare(
        bytes,
        name,
        kind == GraphFileKind.pngExport ? 'image/png' : 'application/pdf',
      ),
      revision,
    );
  }

  Future<void> _openFileHandoff(GraphFileAction action) async {
    final kind = action == GraphFileAction.savePng
        ? GraphFileKind.pngExport
        : GraphFileKind.pdfExport;
    await showDialog<void>(
      context: context,
      builder: (_) => GraphFileHandoffDialog(
        action: action,
        document: _document,
        revision: () => _fileRevision,
        prepare: () => _prepareFileHandoff(kind),
      ),
    );
  }

  Future<void> _exportGraphPdf() =>
      _exportGraphToOpsBrain(GraphFileKind.pdfExport);

  Future<void> _exportGraphPng() =>
      _exportGraphToOpsBrain(GraphFileKind.pngExport);

  // Shared rendering for the PDF and PNG export actions. Returns null (after
  // showing its own message) when the canvas isn't ready yet; callers stop.
  Future<Uint8List?> _renderExportBytes(GraphFileKind kind) async {
    final exportDocument = GraphDocument.fromJson(_document.toJson());
    final isPng = kind == GraphFileKind.pngExport;
    final boundary =
        _canvasBoundaryKey.currentContext?.findRenderObject()
            as GraphSceneRenderBoundary?;
    if (isPng && boundary == null) {
      _showCanvasMessage(
        'Graph export is not ready yet',
        severity: _CanvasMessageSeverity.warning,
      );
      return null;
    }

    final bounds = ExportBoundsCalculator.forDocument(
      _document,
      canvasSize: _canvasSize,
      labels: _labels,
      sceneBounds: _sceneBounds,
      structureVisible: _isLayerVisible(_GraphLayer.structure),
      shapesVisible:
          _isLayerVisible(_GraphLayer.structure) &&
          _isLayerVisible(_GraphLayer.shapes),
      inspectionsVisible: _isLayerVisible(_GraphLayer.inspections),
      treatmentVisible: _isLayerVisible(_GraphLayer.treatment),
      photosVisible: _isLayerVisible(_GraphLayer.photos),
      traceVisible: _traceLayerVisible,
    );
    final legend = buildGraphLegend(
      _annotations,
      shapes: _shapes,
      inspectionsVisible: _isLayerVisible(_GraphLayer.inspections),
      treatmentVisible: _isLayerVisible(_GraphLayer.treatment),
    );
    final brandingLogo = (await rootBundle.load(
      'assets/branding/holloman_exterminators.png',
    )).buffer.asUint8List();
    if (_traceLayerVisible) {
      await Future.wait([
        for (final trace in _traces)
          if (trace.imagery != null)
            TraceImageryCache.instance.load(trace.imagery!),
      ]);
    }
    final pngBytes = await GraphImageExport.capturePng(
      boundary!,
      bounds,
      paintScene: (canvas, size) =>
          _paintScene(canvas, size, interaction: false),
    );
    final pdfBytes = await GraphPdfExport.build(
      documentFont: await rootBundle.load(
        'assets/fonts/holloman/raxhHiqOu8IVPmnRc6SY1KXhnF_Y8fbfCL8.ttf',
      ),
      documentBoldFont: await rootBundle.load(
        'assets/fonts/holloman/raxhHiqOu8IVPmnRc6SY1KXhnF_Y8RHYCL8.ttf',
      ),
      graphPng: pngBytes,
      sourceDocument: exportDocument,
      title: exportDocument.customer.displayName,
      legend: legend,
      measurementSummary: _buildExportMeasurementSummary(),
      brandingLogo: brandingLogo,
      // Diagram/text are vector; marker symbols are high-resolution bitmaps
      // from the existing icon font, avoiding unsupported CFF font embedding.
      photos: _isLayerVisible(_GraphLayer.photos)
          ? await _buildPdfPhotos(exportDocument)
          : const [],
    );
    if (isPng) return await GraphPdfRaster.png(pdfBytes);
    return pdfBytes;
  }

  Future<List<GraphPdfPhoto>> _buildPdfPhotos([GraphDocument? snapshot]) =>
      loadGraphPdfPhotos(
        snapshot ?? _document,
        loadBlob: (key) async =>
            _pendingPhotoBlobs[key] ?? await _repository.loadBlob(key),
      );

  List<GraphMeasurementSummary> _buildExportMeasurementSummary() {
    final summaries = <GraphMeasurementSummary>[];
    for (final shape in _shapes) {
      final segments = <WallSegment>[
        for (final index in shape.segmentIndexes)
          if (index >= 0 && index < _wallSegments.length) _wallSegments[index],
      ];
      final measurements = shapeExportMeasurements(shape, segments);
      if (measurements.isEmpty) continue;
      summaries.add(
        GraphMeasurementSummary(
          label: shape.text.trim().isEmpty ? shape.name : shape.text,
          measurements: measurements,
        ),
      );
    }
    return summaries;
  }

  Rect get _usableViewport {
    final box =
        _canvasViewportKey.currentContext?.findRenderObject() as RenderBox?;
    final size = box?.size ?? const Size(800, 600);
    if (widget.presentationMode) return Offset.zero & size;
    final left = _compactEditor || _mainToolbarCollapsed ? 0.0 : _mainToolbarWidth + 8;
    return Rect.fromLTRB(left.clamp(0.0, math.max(0.0, size.width - 1)), 0,
        size.width, size.height);
  }

  void _zoomBy(double factor) => _zoomAt(_usableViewport.center, factor);
  void _resetZoom() {
    _transformationController.value = EditorViewport.zoomAt(
      _transformationController.value,
      _usableViewport.center,
      1,
    );
    setState(() => _canvasStatus = 'Zoom reset to 100%');
  }

  Rect _compactTraceFitRect(Rect viewport) {
    // Phone acreage/attribution live outside the image. Reserve only the
    // on-canvas controls and selected rotation handle, in screen pixels.
    final top = math.min(96.0, viewport.height * .4);
    final bottom = math.min(68.0, viewport.height * .25);
    final horizontal = math.min(20.0, viewport.width * .1);
    return Rect.fromLTRB(viewport.left + horizontal, viewport.top + top,
        viewport.right - horizontal, viewport.bottom - bottom);
  }

  void _fitDrawing() {
    // Refine screen-sized labels with the deployed audit visibility rules.
    // Compact trace framing omits only trace label margins, which live in the
    // phone's fixed acreage/attribution chrome; visible notes still participate.
    final factor = _drawingScale.presentationFactor;
    final compactTrace =
        _compactEditor && _traceLayerVisible && _traces.isNotEmpty;
    final traceBounds = compactTrace ? TracePresentation.bounds(_traces) : null;
    var fitted = _transformationController.value.clone();
    for (var iteration = 0; iteration < 16; iteration++) {
      final zoom = fitted.getMaxScaleOnAxis() * factor;
      var bounds = ExportBoundsCalculator.forDocument(
        _document,
        padding: 48,
        structureVisible: _isLayerVisible(_GraphLayer.structure),
        shapesVisible: _isLayerVisible(_GraphLayer.shapes),
        inspectionsVisible: _isLayerVisible(_GraphLayer.inspections),
        treatmentVisible: _isLayerVisible(_GraphLayer.treatment),
        photosVisible: _isLayerVisible(_GraphLayer.photos),
        traceVisible: _traceLayerVisible && !compactTrace,
        labels: LabelPresentation(
          zoom: zoom,
          textScale: _labelTextScale,
          bounded: true,
        ),
      );
      if (traceBounds != null) {
        // forDocument's 1×1 origin is a sentinel for no visible non-trace data.
        bounds = bounds == const Rect.fromLTWH(0, 0, 1, 1)
            ? traceBounds
            : bounds.expandToInclude(traceBounds);
      }
      final displayBounds = Rect.fromLTRB(
        bounds.left * factor,
        bounds.top * factor,
        bounds.right * factor,
        bounds.bottom * factor,
      );
      final next = EditorViewport.fit(
        displayBounds,
        compactTrace ? _compactTraceFitRect(_usableViewport) : _usableViewport,
        padding: compactTrace ? 0 : 32,
      );
      final difference = (next.getMaxScaleOnAxis() - fitted.getMaxScaleOnAxis())
          .abs();
      fitted = next;
      if (difference < 0.000001) break;
    }
    _transformationController.value = fitted;
    _fittedViewport = fitted.clone();
    setState(
      () =>
          _canvasStatus = 'Drawing fitted to viewport — calibration unchanged',
    );
  }

  void _toggleGridVisible() {
    setState(() {
      _gridVisible = !_gridVisible;
      _canvasStatus = _gridVisible ? 'Grid visible' : 'Grid hidden';
    });
  }

  void _toggleSnapToGrid() {
    setState(() {
      _snapToGrid = !_snapToGrid;
      _canvasStatus = _snapToGrid ? 'Snap to grid on' : 'Snap to grid off';
    });
  }

  void _setZoomPercent(double percent) {
    _transformationController.value = EditorViewport.zoomAt(
      _transformationController.value,
      _usableViewport.center,
      percent / 100,
    );
    setState(
      () => _canvasStatus = 'Zoom ${percent.round()}% — calibration unchanged',
    );
  }

  String _scaleLabel = '1:1';
  void _setScaleLabel(String value) {
    final requestedScale = double.tryParse(value.split(':').first) ?? 1.0;
    final viewportBox =
        _canvasViewportKey.currentContext?.findRenderObject() as RenderBox?;
    final viewportCenter =
        viewportBox?.size.center(Offset.zero) ?? const Offset(0, 0);
    final anchor = _scenePoint(viewportCenter);
    final nextScale = DrawingScale(feetPerGridUnit: requestedScale);
    final next = _transformationController.value.clone();
    final displayedAnchor = nextScale.toDisplay(anchor);
    final zoom = next.getMaxScaleOnAxis();
    next.setEntry(0, 3, viewportCenter.dx - displayedAnchor.dx * zoom);
    next.setEntry(1, 3, viewportCenter.dy - displayedAnchor.dy * zoom);
    setState(() {
      _drawingScale = nextScale;
      _transformationController.value = next;
      _scaleLabel = value;
      _canvasStatus = '$value • each grid square represents $requestedScale ft';
    });
  }

  void _updateAnnotationLabel(int index, String label) {
    if (index < 0 || index >= _annotations.length) {
      return;
    }

    if (_isAnnotationLocked(_annotations[index])) {
      _showCanvasMessage('Selected layer is locked');
      return;
    }

    _recordSnapshotUndo();
    final nextAnnotations = <GraphAnnotation>[..._annotations];
    nextAnnotations[index] = nextAnnotations[index].copyWith(label: label);

    setState(() {
      _annotations = nextAnnotations;
      _canvasStatus = 'Label updated';
    });
  }

  void _updateAnnotationMarkerType(int index, GraphMarkerType markerType) {
    if (index < 0 || index >= _annotations.length) {
      return;
    }
    if (_isAnnotationLocked(_annotations[index])) {
      _showCanvasMessage('Selected layer is locked');
      return;
    }

    _recordSnapshotUndo();
    final markerDefault = _markerDefaultsFor(markerType);
    final nextAnnotations = <GraphAnnotation>[..._annotations];
    nextAnnotations[index] = nextAnnotations[index].copyWith(
      markerType: markerType,
      color: markerDefault.color,
      size: markerDefault.size,
      label: markerType.shortLabel,
    );

    setState(() {
      _annotations = nextAnnotations;
      _canvasStatus = 'Marker type updated';
    });
  }

  void _updateAnnotationColor(int index, Color color) {
    if (index < 0 || index >= _annotations.length) {
      return;
    }
    if (_isAnnotationLocked(_annotations[index])) {
      _showCanvasMessage('Selected layer is locked');
      return;
    }

    _recordSnapshotUndo();
    final nextAnnotations = <GraphAnnotation>[..._annotations];
    nextAnnotations[index] = nextAnnotations[index].copyWith(color: color);

    setState(() {
      _annotations = nextAnnotations;
      _canvasStatus = 'Marker color updated';
    });
  }

  void _updateAnnotationSize(int index, double size) {
    if (index < 0 || index >= _annotations.length) {
      return;
    }
    if (_isAnnotationLocked(_annotations[index])) {
      _showCanvasMessage('Selected layer is locked');
      return;
    }

    _recordSnapshotUndo();
    final nextAnnotations = <GraphAnnotation>[..._annotations];
    nextAnnotations[index] = nextAnnotations[index].copyWith(size: size);

    setState(() {
      _annotations = nextAnnotations;
      _canvasStatus = 'Marker size updated';
    });
  }

  void _updateAnnotationRotation(int index, double rotationDegrees) {
    if (index < 0 || index >= _annotations.length) {
      return;
    }
    if (_isAnnotationLocked(_annotations[index])) {
      _showCanvasMessage('Selected layer is locked');
      return;
    }

    _recordSnapshotUndo();
    final nextAnnotations = <GraphAnnotation>[..._annotations];
    nextAnnotations[index] = nextAnnotations[index].copyWith(
      rotationDegrees: rotationDegrees,
    );

    setState(() {
      _annotations = nextAnnotations;
      _canvasStatus = 'Marker rotation updated';
    });
  }

  void _updateAnnotationNote(int index, String note) {
    if (index < 0 || index >= _annotations.length) {
      return;
    }
    if (_isAnnotationLocked(_annotations[index])) {
      _showCanvasMessage('Selected layer is locked');
      return;
    }

    _recordSnapshotUndo();
    final nextAnnotations = <GraphAnnotation>[..._annotations];
    nextAnnotations[index] = nextAnnotations[index].copyWith(note: note);

    setState(() {
      _annotations = nextAnnotations;
      _canvasStatus = 'Note updated';
    });
  }

  void _updateTextFontSize(int index, double fontSize) {
    _updateTextStyle(index, fontSize: fontSize, status: 'Text size updated');
  }

  void _updateTextBold(int index, bool bold) {
    _updateTextStyle(index, bold: bold, status: 'Text weight updated');
  }

  void _updateTextItalic(int index, bool italic) {
    _updateTextStyle(index, italic: italic, status: 'Text style updated');
  }

  void _updateTextColor(int index, Color color) {
    _updateTextStyle(index, textColor: color, status: 'Text color updated');
  }

  void _updateTextBackground(int index, Color color) {
    _updateTextStyle(
      index,
      backgroundColor: color,
      status: 'Text background updated',
    );
  }

  void _updateTextBorder(int index, Color color) {
    _updateTextStyle(index, borderColor: color, status: 'Text border updated');
  }

  void _updateTextStyle(
    int index, {
    double? fontSize,
    bool? bold,
    bool? italic,
    Color? textColor,
    Color? backgroundColor,
    Color? borderColor,
    required String status,
  }) {
    if (index < 0 || index >= _annotations.length) {
      return;
    }
    if (_isAnnotationLocked(_annotations[index])) {
      _showCanvasMessage('Selected layer is locked');
      return;
    }

    _recordSnapshotUndo();
    final nextAnnotations = <GraphAnnotation>[..._annotations];
    nextAnnotations[index] = nextAnnotations[index].copyWith(
      fontSize: fontSize,
      bold: bold,
      italic: italic,
      textColor: textColor,
      backgroundColor: backgroundColor,
      borderColor: borderColor,
    );

    setState(() {
      _annotations = nextAnnotations;
      _canvasStatus = status;
    });
  }

  void _setMarkerDefault(int index) {
    if (index < 0 || index >= _annotations.length) {
      return;
    }

    final annotation = _annotations[index];
    if (annotation.kind != GraphAnnotationKind.marker) {
      return;
    }

    setState(() {
      _markerDefaults[annotation.markerType] = _MarkerStyleDefaults(
        color: annotation.color ?? annotation.markerType.defaultColor,
        size: annotation.size,
      );
      _interaction.selectMarker(annotation.markerType);
      _selectedMarkerColor =
          annotation.color ?? annotation.markerType.defaultColor;
      _selectedMarkerSize = annotation.size;
      _canvasStatus =
          '${annotation.markerType.shortLabel} set as marker default';
    });
    // Persist outside setState: this only affects future marker placements,
    // never the document itself, so it must not affect dirty state.
    _persistMarkerDefaults();
  }

  void _setTextDefault(int index) {
    if (index < 0 || index >= _annotations.length) {
      return;
    }

    final annotation = _annotations[index];
    if (annotation.kind != GraphAnnotationKind.text) {
      return;
    }

    setState(() {
      _defaultTextFontSize = annotation.fontSize;
      _defaultTextBold = annotation.bold;
      _defaultTextColor = annotation.textColor;
      _defaultTextBackground = annotation.backgroundColor;
      _defaultTextBorder = annotation.borderColor;
      _canvasStatus = 'Text style set as default';
    });
  }

  void _setLineDefault(int index) {
    if (index < 0 || index >= _wallSegments.length) {
      return;
    }

    final segment = _wallSegments[index];
    setState(() {
      final preset = _selectedDrawingPreset;
      if (preset != null && preset.kind == GraphDrawingPresetKind.line) {
        final current = _drawingDefaultsFor(preset);
        _drawingPresetDefaults[preset] = current.copyWith(
          lineColor: segment.color,
          lineWidth: segment.strokeWidth,
          linePattern: segment.pattern,
        );
        _canvasStatus = '${preset.label} line style set as default';
      } else {
        if (segment.hasArrow) {
          _defaultArrowColor = segment.color;
          _defaultArrowWidth = segment.strokeWidth;
          _defaultArrowPattern = segment.pattern;
          _canvasStatus = 'Arrow style set as default';
        } else {
          _defaultLineColor = segment.color;
          _defaultLineWidth = segment.strokeWidth;
          _defaultLinePattern = segment.pattern;
          _canvasStatus = 'Line style set as default';
        }
      }
    });
  }

  void _setShapeDefault(int index) {
    if (index < 0 || index >= _shapes.length) {
      return;
    }

    final shape = _shapes[index];
    setState(() {
      final preset = shape.preset;
      if (preset != null && preset.kind == GraphDrawingPresetKind.area) {
        final current = _drawingDefaultsFor(preset);
        _drawingPresetDefaults[preset] = current.copyWith(
          fillColor: shape.fillColor,
          clearFillColor: shape.fillColor == null,
          fillOpacity: shape.fillOpacity,
          borderColor: shape.borderColor,
          borderWidth: shape.borderWidth,
          pattern: shape.pattern,
        );
        _canvasStatus = '${preset.label} style set as default';
      } else {
        _defaultShapeFillColor = shape.fillColor;
        _defaultShapeFillOpacity = shape.fillOpacity;
        _defaultShapeBorderColor = shape.borderColor;
        _defaultShapeBorderWidth = shape.borderWidth;
        _defaultShapePattern = shape.pattern;
        _canvasStatus = 'Shape style set as default';
      }
    });
  }

  void _setFreehandDefault(int index) {
    if (index < 0 || index >= _freehandStrokes.length) {
      return;
    }

    final stroke = _freehandStrokes[index];
    setState(() {
      _defaultFreehandColor = stroke.color;
      _defaultFreehandWidth = stroke.strokeWidth;
      _defaultFreehandOpacity = stroke.opacity;
      _canvasStatus = 'Freehand style set as default';
    });
  }

  void _updateSegmentColor(int index, Color color) {
    if (index < 0 || index >= _wallSegments.length) {
      return;
    }
    if (_isLayerLocked(_GraphLayer.structure)) {
      _showCanvasMessage('Structure layer is locked');
      return;
    }

    _recordSnapshotUndo();
    final nextSegments = <WallSegment>[..._wallSegments];
    nextSegments[index] = nextSegments[index].copyWith(color: color);
    setState(() {
      _wallSegments = nextSegments;
      _canvasStatus = 'Line color updated';
    });
  }

  void _updateSegmentPattern(int index, LinePattern pattern) {
    if (index < 0 || index >= _wallSegments.length) {
      return;
    }
    if (_isLayerLocked(_GraphLayer.structure)) {
      _showCanvasMessage('Structure layer is locked');
      return;
    }

    _recordSnapshotUndo();
    final nextSegments = <WallSegment>[..._wallSegments];
    nextSegments[index] = nextSegments[index].copyWith(pattern: pattern);
    setState(() {
      _wallSegments = nextSegments;
      _canvasStatus = 'Line pattern updated';
    });
  }

  void _updateSegmentWidth(int index, double strokeWidth) {
    if (index < 0 || index >= _wallSegments.length) {
      return;
    }
    if (_isLayerLocked(_GraphLayer.structure)) {
      _showCanvasMessage('Structure layer is locked');
      return;
    }

    _recordSnapshotUndo();
    final nextSegments = <WallSegment>[..._wallSegments];
    nextSegments[index] = nextSegments[index].copyWith(
      strokeWidth: strokeWidth,
    );
    setState(() {
      _wallSegments = nextSegments;
      _canvasStatus = 'Line width updated';
    });
  }

  void _updateSegmentArrow(int index, bool hasArrow) {
    if (index < 0 || index >= _wallSegments.length) {
      return;
    }
    if (_isLayerLocked(_GraphLayer.structure)) {
      _showCanvasMessage('Structure layer is locked');
      return;
    }

    _recordSnapshotUndo();
    final nextSegments = <WallSegment>[..._wallSegments];
    nextSegments[index] = nextSegments[index].copyWith(hasArrow: hasArrow);
    setState(() {
      _wallSegments = nextSegments;
      _canvasStatus = hasArrow ? 'Arrow enabled' : 'Arrow disabled';
    });
  }

  void _updateFreehandColor(int index, Color color) {
    if (index < 0 || index >= _freehandStrokes.length) {
      return;
    }
    if (_isLayerLocked(_GraphLayer.structure)) {
      _showCanvasMessage('Structure layer is locked');
      return;
    }

    _recordSnapshotUndo();
    final nextStrokes = <FreehandStroke>[..._freehandStrokes];
    nextStrokes[index] = nextStrokes[index].copyWith(color: color);
    setState(() {
      _freehandStrokes = nextStrokes;
      _canvasStatus = 'Freehand color updated';
    });
  }

  void _updateFreehandWidth(int index, double strokeWidth) {
    if (index < 0 || index >= _freehandStrokes.length) {
      return;
    }
    if (_isLayerLocked(_GraphLayer.structure)) {
      _showCanvasMessage('Structure layer is locked');
      return;
    }

    _recordSnapshotUndo();
    final nextStrokes = <FreehandStroke>[..._freehandStrokes];
    nextStrokes[index] = nextStrokes[index].copyWith(strokeWidth: strokeWidth);
    setState(() {
      _freehandStrokes = nextStrokes;
      _canvasStatus = 'Freehand width updated';
    });
  }

  void _updateFreehandOpacity(int index, double opacity) {
    if (index < 0 || index >= _freehandStrokes.length) {
      return;
    }
    if (_isLayerLocked(_GraphLayer.structure)) {
      _showCanvasMessage('Structure layer is locked');
      return;
    }

    _recordSnapshotUndo();
    final nextStrokes = <FreehandStroke>[..._freehandStrokes];
    nextStrokes[index] = nextStrokes[index].copyWith(opacity: opacity);
    setState(() {
      _freehandStrokes = nextStrokes;
      _canvasStatus = 'Freehand opacity updated';
    });
  }

  void _updateShapeName(int index, String name) {
    if (index < 0 || index >= _shapes.length) {
      return;
    }

    if (_isLayerLocked(_GraphLayer.shapes)) {
      _showCanvasMessage('Shapes layer is locked');
      return;
    }

    _recordSnapshotUndo();
    final nextShapes = <GraphShape>[..._shapes];
    nextShapes[index] = nextShapes[index].copyWith(name: name);

    setState(() {
      _shapes = nextShapes;
      _canvasStatus = 'Shape name updated';
    });
  }

  void _updateTraceLabel(int index, String label) {
    if (index < 0 ||
        index >= _traces.length ||
        _isLayerLocked(_GraphLayer.trace)) {
      return;
    }
    _recordSnapshotUndo();
    final nextTraces = <TraceGeometry>[..._traces];
    nextTraces[index] = nextTraces[index].copyWith(label: label);
    setState(() {
      _document.replaceTraces(nextTraces);
      _canvasStatus = 'Trace label updated';
    });
  }

  void _updateShapeFill(int index, Color? fillColor) {
    if (index < 0 || index >= _shapes.length) {
      return;
    }

    if (_isLayerLocked(_GraphLayer.shapes)) {
      _showCanvasMessage('Shapes layer is locked');
      return;
    }

    _recordSnapshotUndo();
    final nextShapes = <GraphShape>[..._shapes];
    nextShapes[index] = nextShapes[index].copyWith(
      fillColor: fillColor,
      clearFillColor: fillColor == null,
      fillOpacity: _fillOpacityForColor(fillColor),
    );

    setState(() {
      _shapes = nextShapes;
      _canvasStatus = 'Shape fill updated';
    });
  }

  double _fillOpacityForColor(Color? color) {
    for (final choice in _ShapeFillChoice.values) {
      if (choice.color == color) {
        return choice.opacity;
      }
    }

    return color == null ? 0 : 0.32;
  }

  _ShapeFillChoice _shapeFillChoiceForColor(Color? color) {
    for (final choice in _ShapeFillChoice.values) {
      if (choice.color == color) {
        return choice;
      }
    }

    return _ShapeFillChoice.none;
  }

  _ShapeBorderChoice _shapeBorderChoiceForColor(Color color) {
    for (final choice in _ShapeBorderChoice.values) {
      if (choice.color == color) {
        return choice;
      }
    }

    return _ShapeBorderChoice.darkGreen;
  }

  void _updateShapeBorderColor(int index, Color borderColor) {
    if (index < 0 || index >= _shapes.length) {
      return;
    }

    if (_isLayerLocked(_GraphLayer.shapes)) {
      _showCanvasMessage('Shapes layer is locked');
      return;
    }

    _recordSnapshotUndo();
    final nextShapes = <GraphShape>[..._shapes];
    nextShapes[index] = nextShapes[index].copyWith(borderColor: borderColor);

    setState(() {
      _shapes = nextShapes;
      _canvasStatus = 'Shape border updated';
    });
  }

  void _updateShapeBorderWidth(int index, double borderWidth) {
    if (index < 0 || index >= _shapes.length) {
      return;
    }

    if (_isLayerLocked(_GraphLayer.shapes)) {
      _showCanvasMessage('Shapes layer is locked');
      return;
    }

    _recordSnapshotUndo();
    final nextShapes = <GraphShape>[..._shapes];
    nextShapes[index] = nextShapes[index].copyWith(borderWidth: borderWidth);

    setState(() {
      _shapes = nextShapes;
      _canvasStatus = 'Shape border width updated';
    });
  }

  void _updateShapePattern(int index, GraphShapePattern pattern) {
    if (index < 0 || index >= _shapes.length) {
      return;
    }

    if (_isLayerLocked(_GraphLayer.shapes)) {
      _showCanvasMessage('Shapes layer is locked');
      return;
    }

    _recordSnapshotUndo();
    final nextShapes = <GraphShape>[..._shapes];
    nextShapes[index] = nextShapes[index].copyWith(pattern: pattern);

    setState(() {
      _shapes = nextShapes;
      _canvasStatus = 'Shape pattern updated';
    });
  }

  void _updateShapeFoundationType(
    int index,
    StructureFoundationType foundationType,
  ) {
    if (index < 0 || index >= _shapes.length) {
      return;
    }
    if (_isLayerLocked(_GraphLayer.shapes)) {
      _showCanvasMessage('Shapes layer is locked');
      return;
    }

    _recordSnapshotUndo();
    final nextShapes = <GraphShape>[..._shapes];
    final nextProperties = <String, Object?>{
      ...nextShapes[index].extraProperties,
      'foundationType': foundationType.name,
    };
    nextShapes[index] = nextShapes[index].copyWith(
      extraProperties: nextProperties,
    );
    setState(() {
      _shapes = nextShapes;
      _canvasStatus = 'Main Structure foundation updated';
    });
  }

  void _recordSnapshotUndo() {
    if (_applyingHistory) {
      return;
    }
    _undoStack.add(
      _UndoEntry(
        _UndoKind.snapshot,
        previousSnapshot: _EditorSnapshot.capture(this),
      ),
    );
    _redoStack.clear();
  }

  String? get _latestPropertyLineMeasurementSummary {
    for (final shape in _shapes.reversed) {
      if (shape.preset != GraphDrawingPreset.propertyLine || !shape.closed) {
        continue;
      }
      final shapeSegments = <WallSegment>[
        for (final index in shape.segmentIndexes)
          if (index >= 0 && index < _wallSegments.length) _wallSegments[index],
      ];
      final summary = shapeMeasurementSummary(shape, shapeSegments);
      if (summary.isNotEmpty) {
        return summary;
      }
    }
    return null;
  }

  MouseCursor get _canvasCursor {
    final hovered = _hoverSelection;
    if (_selectedTool == CanvasTool.select && hovered != null) {
      return _isSelectionEditable(hovered)
          ? SystemMouseCursors.move
          : SystemMouseCursors.click;
    }
    if (_interaction.dragging) {
      return SystemMouseCursors.grabbing;
    }
    return switch (_selectedTool) {
      CanvasTool.pan => SystemMouseCursors.grab,
      CanvasTool.structure ||
      CanvasTool.rectangle ||
      CanvasTool.square ||
      CanvasTool.circle ||
      CanvasTool.ellipse ||
      CanvasTool.triangle ||
      CanvasTool.wall ||
      CanvasTool.arrow ||
      CanvasTool.curve ||
      CanvasTool.freehand ||
      CanvasTool.callout ||
      CanvasTool.marker ||
      CanvasTool.photo =>
        SystemMouseCursors.precise,
      CanvasTool.text => SystemMouseCursors.text,
      CanvasTool.select => SystemMouseCursors.basic,
    };
  }

  Widget? _buildInlineShapeTextEditor(int index, Size viewportSize) {
    final bounds = _shapeBounds(_shapes[index]);
    if (bounds == null) return null;
    final anchor = MatrixUtils.transformPoint(
      _transformationController.value,
      _drawingScale.toDisplay(bounds.center),
    );
    final fontSize =
        (_shapes[index].extraProperties['textSize'] as num?)?.toDouble() ?? 15;
    final width = math.min(220.0, viewportSize.width - 16);
    void resizeText(double delta) {
      setState(() {
        final next = [..._shapes];
        next[index] = next[index].copyWith(
          extraProperties: {
            ...next[index].extraProperties,
            'textSize': (fontSize + delta).clamp(10, 32),
          },
        );
        _shapes = next;
      });
    }

    return Positioned(
      left: (anchor.dx - width / 2)
          .clamp(8, math.max(8, viewportSize.width - width - 8))
          .toDouble(),
      top: (anchor.dy - 72)
          .clamp(8, math.max(8, viewportSize.height - 104))
          .toDouble(),
      width: width,
      child: Material(
        color: Colors.white,
        borderRadius: BorderRadius.circular(8),
        child: Column(
          verticalDirection: VerticalDirection.up,
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              key: const ValueKey('inline-shape-text-editor'),
              controller: _inlineTextController,
              focusNode: _inlineTextFocusNode,
              autofocus: true,
              textAlign: TextAlign.center,
              maxLines: null,
              style: TextStyle(fontSize: fontSize),
              decoration: const InputDecoration(
                hintText: 'Shape text',
                isDense: true,
              ),
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => _finishInlineTextEditing(),
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                IconButton(
                  tooltip: 'Smaller shape text',
                  icon: const Icon(Icons.text_decrease),
                  onPressed: () => resizeText(-2),
                ),
                IconButton(
                  tooltip: 'Larger shape text',
                  icon: const Icon(Icons.text_increase),
                  onPressed: () => resizeText(2),
                ),
                IconButton(
                  tooltip: 'Done editing text',
                  icon: const Icon(Icons.check),
                  onPressed: _finishInlineTextEditing,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget? _buildInlineTextEditor(Size viewportSize) {
    final shapeIndex = _inlineTextShapeIndex;
    if (shapeIndex != null) {
      return _buildInlineShapeTextEditor(shapeIndex, viewportSize);
    }
    final index = _inlineTextAnnotationIndex;
    if (index == null || index < 0 || index >= _annotations.length) {
      return null;
    }

    final annotation = _annotations[index];
    final textPainter = TextPainter(
      text: TextSpan(
        text: _inlineTextController.text.isEmpty
            ? 'Type note'
            : _inlineTextController.text,
        style: TextStyle(
          fontSize: annotation.fontSize,
          fontWeight: annotation.bold ? FontWeight.w800 : FontWeight.w500,
          fontStyle: annotation.italic ? FontStyle.italic : FontStyle.normal,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: 260);
    final width =
        math.max(132.0, math.min(280.0, textPainter.width + 32)).toDouble();
    final noteAnchor = GraphAnnotationsPainter.isCallout(annotation)
        ? GraphAnnotationsPainter.textBounds(
            annotation,
            _labels,
            sceneBounds: _sceneBounds,
          ).center
        : annotation.point.offset;
    final anchor = MatrixUtils.transformPoint(
      _transformationController.value,
      _drawingScale.toDisplay(noteAnchor),
    );
    final left = (anchor.dx - (width / 2))
        .clamp(8.0, math.max(8, viewportSize.width - width - 8))
        .toDouble();
    final top = (anchor.dy - 28)
        .clamp(8.0, math.max(8, viewportSize.height - 56))
        .toDouble();

    return Positioned(
      left: left,
      top: top,
      width: width,
      child: Material(
        color: Colors.transparent,
        child: TextField(
          key: const ValueKey('inline-canvas-text-editor'),
          controller: _inlineTextController,
          focusNode: _inlineTextFocusNode,
          autofocus: true,
          maxLines: null,
          minLines: 1,
          textAlign: TextAlign.center,
          textInputAction: TextInputAction.done,
          style: TextStyle(
            color: annotation.textColor,
            fontSize: annotation.fontSize,
            fontWeight: annotation.bold ? FontWeight.w800 : FontWeight.w500,
            fontStyle: annotation.italic ? FontStyle.italic : FontStyle.normal,
          ),
          decoration: InputDecoration(
            isDense: true,
            hintText: 'Type note',
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 10,
              vertical: 8,
            ),
            filled: true,
            fillColor: annotation.backgroundColor,
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(7),
              borderSide: BorderSide(color: annotation.borderColor, width: 2),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(7),
              borderSide: BorderSide(color: annotation.borderColor, width: 2),
            ),
          ),
          onChanged: (_) => setState(() {}),
          onSubmitted: (_) => _finishInlineTextEditing(),
        ),
      ),
    );
  }

  Future<void> _showAboutDialog() async {
    final packageInfo = await PackageInfo.fromPlatform();

    if (!mounted) return;

    showAboutDialog(
      context: context,
      applicationName: 'BugManGraphs',
      applicationVersion: '${packageInfo.version}+${packageInfo.buildNumber}',
      applicationLegalese: '© 2026 Holloman Exterminators',
      children: const [
        SizedBox(height: 12),
        Text('Environment: Production'),
        Text('Hosted on Cloudflare Pages'),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_cloudSession != null && !_cloudSession!.workspace.account.active) {
      return Scaffold(
        appBar: AppBar(title: const Text('Sign in required')),
        body: const Center(
          child: Text(
            'Sign in to the original account to access this graph. Recovery remains stored on this device.',
          ),
        ),
      );
    }
    if (_document.requiresStationWorkspace) {
      return Scaffold(
        appBar: AppBar(title: const Text('Open station graph in OpsBrain')),
        body: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(GraphDocument.stationWorkspaceMessage),
                  const SizedBox(height: 20),
                  FilledButton.icon(
                    onPressed: () => (widget.onPortalSignIn ??
                        openPortalSignIn)(opsBrainHomeUrl(Uri.base)),
                    icon: const Icon(Icons.open_in_new),
                    label: const Text('Open OpsBrain'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }
    if (widget.presentationMode) {
      return _buildPresentationView(context);
    }
    final compactPanels = _compactEditor;
    const sidePanelWidth = 268.0;
    const canvasRightInset = 12.0;
    const canvasLeftInset = 12.0;
    final keyboardVisible =
        compactPanels && MediaQuery.viewInsetsOf(context).bottom > 0;
    final compactPanelOpen = compactPanels &&
        (!_mainToolbarCollapsed || _sidePanelMode != null);
    final hasVisibleTrace = _traceLayerVisible && _traces.isNotEmpty;
    final overviewTrace = hasVisibleTrace &&
            (compactPanels ||
                _selection == null ||
                _selection?.traceIndex != null)
        ? _traces[_selection?.traceIndex ?? _traces.length - 1]
        : null;
    final attribution = overviewTrace?.imagery?.attribution;
    final traceOverviewShown = overviewTrace != null && !keyboardVisible;
    // Attribution can change with the selection. Keep the desktop drawing
    // bounds stable through pointer-down and the rest of a drag.
    final reserveAttribution = compactPanels
        ? attribution != null
        : hasVisibleTrace &&
            _traces.any((trace) => trace.imagery?.attribution != null);
    final chooseOverlapAvailable = _selection != null &&
        _lastTapSceneOffset != null &&
        _objectsAt(_lastTapSceneOffset!).length > 1;
    final changeShapeTypeAvailable =
        _selection?.shapeIndex != null && _isSelectionEditable(_selection!);
    final canvasBottomInset = (keyboardVisible || compactPanelOpen
            ? 12.0
            : _quickToolbarCollapsed
                ? 64.0
                : compactPanels
                    ? 84.0
                    : (MediaQuery.sizeOf(context).width < 760 ? 126.0 : 82.0)) +
        (reserveAttribution ? 18 : 0);
    final documentTitle = _document.customer.displayName;
    final propertyLineSummary = _latestPropertyLineMeasurementSummary;
    final viewportWidth = MediaQuery.sizeOf(context).width;
    final showPropertyLine = propertyLineSummary != null &&
        !(compactPanels && traceOverviewShown) &&
        (_sidePanelMode == null || viewportWidth >= 720);
    final selectionActionsInOptions =
        traceOverviewShown ||
        (!compactPanels &&
            (showPropertyLine || (hasVisibleTrace && _sidePanelMode != null)));
    final landscape =
        MediaQuery.orientationOf(context) == Orientation.landscape;
    // Keep room for the four drawing controls as well as the normal quick bar.
    final toolbarsFitSideBySide = landscape &&
        viewportWidth -
                MediaQuery.paddingOf(context).horizontal -
                canvasLeftInset -
                _mainToolbarWidth -
                12 -
                canvasRightInset >=
            200;

    Widget editorToolbar(_EditorToolbarPart part) =>
        ValueListenableBuilder<Matrix4>(
          valueListenable: _transformationController,
          builder: (context, matrix, child) => _TopEditorToolbar(
            part: part,
            onToggleLayers: _toggleLayersPanel,
            onDeleteSelection: _deleteSelection,
            quickActions: _quickToolbarActions,
            onQuickAction: _activateToolbarAction,
            onResetQuickTools: _resetQuickToolbar,
            onChooseOverlap: selectionActionsInOptions && chooseOverlapAvailable
                ? () => _chooseOverlappingObjects(_lastTapSceneOffset!)
                : null,
            onChangeShapeType: selectionActionsInOptions &&
                    changeShapeTypeAvailable
                ? () => _classifySketch(_selection!.shapeIndex!, editing: true)
                : null,
            drawingRatioLabel: _scaleLabel,
            onDrawingRatioChanged: _setScaleLabel,
            onLabelSmaller: () => setState(
              () => _labelTextScale = (_labelTextScale - 0.15).clamp(0.7, 1.6),
            ),
            onLabelLarger: () => setState(
              () => _labelTextScale = (_labelTextScale + 0.15).clamp(0.7, 1.6),
            ),
            onFinish: _finishWallPath,
            finishLabel: _selectedTool == CanvasTool.wall
                ? 'Finish Line'
                : 'Close Shape',
            onClear: _confirmClearGraph,
            onSaveGraphFile: _handleGraphFileSaveTapped,
            onEditGraphInformation: _editGraphInformation,
            onSavePng: () => _openFileHandoff(GraphFileAction.savePng),
            onSavePdf: () => _openFileHandoff(GraphFileAction.savePdf),
            onEmailPdf: () => _openFileHandoff(GraphFileAction.emailPdf),
            onExportPdf: _exportGraphPdf,
            onExportPng: _exportGraphPng,
            onSaveAndCreateSalesBrainReport: _saveAndCreateSalesBrainReport,
            onNewWithExistingStructure: _newGraphWithExistingStructure,
            onZoomIn: () => _zoomBy(1.2),
            onZoomOut: () => _zoomBy(1 / 1.2),
            onResetZoom: _resetZoom,
            gridVisible: _gridVisible,
            onToggleGrid: _toggleGridVisible,
            snapToGrid: _snapToGrid,
            onToggleSnapToGrid: _toggleSnapToGrid,
            onFitDrawing: _fitDrawing,
            scaleLabel: EditorViewport.label(matrix),
            onScaleChanged: _setZoomPercent,
          ),
        );

    final scaffold = Scaffold(
      appBar: AppBar(
        flexibleSpace: const DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: [Color(0xFFFBFAF8), Color(0xFFF3E9EC)],
              begin: Alignment.centerLeft,
              end: Alignment.centerRight,
            ),
          ),
        ),
        toolbarHeight: _cloudSession == null ? 40 : 48,
        title: GraphTitle(
          (_cloudSession == null
                  ? _document.isDirty
                  : _cloudSession!.hasUnpersistedEdits)
              ? '$documentTitle • Unsaved'
              : documentTitle,
        ),
        actions: [
          if (_cloudSession != null)
            IconButton(
              tooltip: _cloudSession!.statusText,
              onPressed: _showCloudSync,
              icon: Icon(
                _cloudSession!.phase == GraphDraftPhase.synced
                    ? Icons.cloud_done_outlined
                    : Icons.cloud_sync_outlined,
              ),
            ),
          PopupMenuButton<String>(
            onSelected: (value) {
              if (value == 'about') {
                _showAboutDialog();
              }
            },
            itemBuilder: (context) => const [
              PopupMenuItem(value: 'about', child: Text('About BugManGraphs')),
            ],
          ),
        ],
      ),
      body: Focus(
        focusNode: _editorFocusNode,
        autofocus: true,
        onKeyEvent: _handleKeyEvent,
        child: SafeArea(
          child: Column(
            children: [
              if (_canvasNotice != null) _buildCanvasNotice(),
              Expanded(
                child: LayoutBuilder(builder: (context, constraints) {
                  final textScaler = MediaQuery.textScalerOf(context);
                  final panelLeftInset =
                      _mainToolbarCollapsed ? 12.0 : _mainToolbarWidth + 24;
                  final panelRightInset =
                      _sidePanelMode == null ? 12.0 : sidePanelWidth + 24;
                  final betweenPanels =
                      constraints.maxWidth - panelLeftInset - panelRightInset;
                  final fullWidthOverview = !compactPanels &&
                      hasVisibleTrace &&
                      betweenPanels < textScaler.scale(320);
                  final overviewLeft = compactPanels || fullWidthOverview
                      ? 12.0
                      : panelLeftInset;
                  final overviewRight = compactPanels || fullWidthOverview
                      ? 12.0
                      : panelRightInset;
                  final overviewWidth =
                      constraints.maxWidth - overviewLeft - overviewRight;
                  final wideOverview = overviewWidth >=
                      (compactPanels ? 560.0 : textScaler.scale(560));
                  final overviewHeight = textScaler.scale(wideOverview ? 28 : 44);
                  // The desktop band belongs to the visible trace layer. A
                  // non-trace selection hides its text but cannot move the scene.
                  final reserveOverview =
                      compactPanels ? traceOverviewShown : hasVisibleTrace;
                  final overviewTop = compactPanels ? 8.0 : 64.0;
                  final canvasTop = reserveOverview
                      ? overviewTop + overviewHeight + 8
                      : compactPanels
                          ? 8.0
                          : 54.0;
                  final panelTop = fullWidthOverview ? canvasTop : 54.0;
                  final panelBottom =
                      constraints.maxHeight - canvasBottomInset - 8;
                  final availableHeight =
                      math.max(1.0, panelBottom - canvasTop);
                  // A portrait keyboard reduces body height, not orientation.
                  final dockOnRight = landscape;
                  final emptyProperties =
                      _sidePanelMode == _SidePanelMode.properties &&
                          _selection == null;
                  final dockWidth = dockOnRight
                      ? math.min(sidePanelWidth,
                          math.max(244.0, constraints.maxWidth * .42))
                      : constraints.maxWidth - 24;
                  final requestedPanelHeight = !_mainToolbarCollapsed
                      ? CanvasToolbar.compactHeight(
                          dockWidth, MediaQuery.textScalerOf(context))
                      : emptyProperties ? 112.0
                      : _sidePanelMode == _SidePanelMode.properties ? 176.0 : 224.0;
                  final dockHeight = math.min(requestedPanelHeight,
                      dockOnRight ? availableHeight :
                          math.max(68.0,
                              availableHeight - (keyboardVisible ? 32 : 96)));
                  final dock = Rect.fromLTWH(
                    constraints.maxWidth - dockWidth - 12,
                    dockOnRight ? canvasTop : panelBottom - dockHeight,
                    dockWidth,
                    dockHeight,
                  );
                  final dockVisible = compactPanels &&
                      (!_mainToolbarCollapsed || _sidePanelMode != null);
                  final canvasRect = Rect.fromLTRB(
                    canvasLeftInset,
                    canvasTop,
                    constraints.maxWidth -
                        canvasRightInset -
                        (dockVisible && dockOnRight ? dockWidth + 8 : 0),
                    constraints.maxHeight -
                        canvasBottomInset -
                        (dockVisible && !dockOnRight ? dockHeight + 16 : 0),
                  );
                  return Stack(
                    children: [
                      Positioned.fromRect(
                        rect: canvasRect,
                        child: LayoutBuilder(
                          builder: (context, constraints) {
                            _centerCanvasInViewport(constraints.biggest);
                            return MouseRegion(
                              cursor: _canvasCursor,
                              child: Semantics(
                                label: 'Drawing canvas',
                                container: true,
                                // Pointer input belongs to the canvas listener
                                // and the controls painted above it.
                                hitTestBehavior:
                                    ui.SemanticsHitTestBehavior.transparent,
                                child: Listener(
                                  key: _canvasViewportKey,
                                  behavior: HitTestBehavior.opaque,
                                  onPointerDown: _handlePointerDown,
                                  onPointerMove: _handlePointerMove,
                                  onPointerHover: _handlePointerHover,
                                  onPointerUp: _handlePointerUp,
                                  onPointerCancel: _handlePointerCancel,
                                  onPointerSignal: _handlePointerSignal,
                                  child: InteractiveViewer(
                                    transformationController:
                                        _transformationController,
                                    panEnabled:
                                        _selectedTool == CanvasTool.pan ||
                                            _spacePanActive,
                                    scaleEnabled: true,
                                    constrained: false,
                                    minScale: EditorViewport.minScale,
                                    maxScale: EditorViewport.maxScale,
                                    // Traces can extend beyond the fixed drawing
                                    // surface. Do not let gesture bounds override
                                    // their fitted scale or prevent panning.
                                    boundaryMargin: const EdgeInsets.all(
                                      double.infinity,
                                    ),
                                    child: Transform.scale(
                                      scale: _drawingScale.presentationFactor,
                                      alignment: Alignment.topLeft,
                                      child: GraphSceneBoundary(
                                        key: _canvasBoundaryKey,
                                        sceneBounds: _sceneBounds,
                                        child: _CanvasSurface(
                                          canvasSize: _canvasSize,
                                          sceneBounds: _sceneBounds,
                                          wallSegments: _wallSegments,
                                          annotations: _annotations,
                                          shapes: _shapes,
                                          freehandStrokes: _freehandStrokes,
                                          traces: _traces,
                                          draftFreehandPoints:
                                              _draftFreehandPoints,
                                          previewShapeSegments:
                                              _previewShapeSegments,
                                          previewShape: _previewShape,
                                          hiddenSegmentIndexes:
                                              _shapeSegmentIndexSet,
                                          gridVisible: _gridVisible,
                                          drawingScale: _drawingScale,
                                          labels: _labels,
                                          selectedSegmentIndex:
                                              _selection?.segmentIndex,
                                          selectedAnnotationIndex:
                                              _selection?.annotationIndex,
                                          selectedShapeIndex:
                                              _selection?.shapeIndex,
                                          selectedFreehandIndex:
                                              _selection?.freehandIndex,
                                          selectedTraceIndex:
                                              _selection?.traceIndex,
                                          hoveredSegmentIndex:
                                              _hoverSelection?.segmentIndex,
                                          hoveredAnnotationIndex:
                                              _hoverSelection?.annotationIndex,
                                          hoveredShapeIndex:
                                              _hoverSelection?.shapeIndex,
                                          hoveredFreehandIndex:
                                              _hoverSelection?.freehandIndex,
                                          hoveredTraceIndex:
                                              _hoverSelection?.traceIndex,
                                          activeWallStart: _activeWallStart,
                                          previewSegment: _previewSegment,
                                          treatmentCalloutTip:
                                              _treatmentCalloutTip,
                                          treatmentCalloutBox:
                                              _treatmentCalloutBox,
                                          activeCalloutKind: _activeCalloutKind,
                                          structureVisible: _isLayerVisible(
                                            _GraphLayer.structure,
                                          ),
                                          shapesVisible: _isLayerVisible(
                                                _GraphLayer.structure,
                                              ) &&
                                              _isLayerVisible(
                                                _GraphLayer.shapes,
                                              ),
                                          inspectionsVisible: _isLayerVisible(
                                            _GraphLayer.inspections,
                                          ),
                                          treatmentVisible: _isLayerVisible(
                                            _GraphLayer.treatment,
                                          ),
                                          photosVisible: _isLayerVisible(
                                            _GraphLayer.photos,
                                          ),
                                          traceLayerVisible: _traceLayerVisible,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                      if (compactPanels && !keyboardVisible) ...[
                        Positioned(
                          top: canvasRect.top + 4,
                          right: constraints.maxWidth - canvasRect.right + 4,
                          child: Material(
                            key: const ValueKey('canvas-history-controls'),
                            elevation: 2,
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(16),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton(
                                  tooltip: 'Undo',
                                  constraints: const BoxConstraints.tightFor(width: 44, height: 44),
                                  padding: EdgeInsets.zero,
                                  onPressed: _undoStack.isNotEmpty || _activeWallStart != null
                                      ? _undoLastAction
                                      : null,
                                  icon: const Icon(Icons.undo),
                                ),
                                IconButton(
                                  tooltip: 'Redo',
                                  constraints: const BoxConstraints.tightFor(width: 44, height: 44),
                                  padding: EdgeInsets.zero,
                                  onPressed: _redoStack.isNotEmpty ? _redoLastAction : null,
                                  icon: const Icon(Icons.redo),
                                ),
                              ],
                            ),
                          ),
                        ),
                        if (canvasRect.height >= 180 && canvasRect.width >= 260)
                          Positioned(
                            left: canvasRect.left + 4,
                            top: canvasRect.top + 4,
                            width: math.min(260.0, canvasRect.width - 104),
                            child: _CanvasZoomSlider(
                              controller: _transformationController,
                              anchor: () => _usableViewport.center,
                            ),
                          ),
                        Positioned(
                          right: constraints.maxWidth - canvasRect.right + 8,
                          bottom: constraints.maxHeight - canvasRect.bottom + 8,
                          child: FloatingActionButton(
                            key: const ValueKey('canvas-tools-button'),
                            tooltip: 'Show main toolbar',
                            backgroundColor: const Color(0xFFB90916),
                            foregroundColor: Colors.white,
                            shape: const CircleBorder(),
                            onPressed: _showMainToolbar,
                            child: const Icon(Icons.handyman_outlined, size: 25),
                          ),
                        ),
                      ],
                      if (_isInlineTextEditing)
                        Positioned.fromRect(
                          rect: canvasRect,
                          child: LayoutBuilder(
                            builder: (context, constraints) => AnimatedBuilder(
                              animation: _transformationController,
                              builder: (context, _) => Stack(
                                children: [
                                  if (_buildInlineTextEditor(
                                          constraints.biggest)
                                      case final editor?)
                                    editor,
                                ],
                              ),
                            ),
                          ),
                        ),
                      Positioned.fromRect(
                        rect: compactPanels
                            ? dock
                            : Rect.fromLTRB(
                                12,
                                panelTop,
                                12 + _mainToolbarWidth,
                                constraints.maxHeight -
                                    (landscape && !toolbarsFitSideBySide
                                        ? 80
                                        : 12),
                              ),
                        child: LayoutBuilder(
                          builder: (context, constraints) => Offstage(
                            offstage: _mainToolbarCollapsed,
                            child: ExcludeFocus(
                              excluding: _mainToolbarCollapsed,
                              child: CanvasToolbar(
                                width: constraints.maxWidth,
                                compact: compactPanels,
                                onActionAdded: _addQuickToolbarAction,
                                panelHeader: compactPanels
                                    ? _compactPanelHeader('Tools', dark: true,
                                        hideTooltip: 'Hide main toolbar',
                                        onHide: () => setState(
                                            () => _mainToolbarCollapsed = true))
                                    : null,
                                selectedTool: _selectedTool,
                                selectedMarkerType: _selectedMarkerType,
                                selectedDrawingPreset: _selectedDrawingPreset,
                                onToolSelected: _selectTool,
                                onMarkerSelected: _selectMarker,
                                onDrawingPresetSelected: _selectDrawingPreset,
                                traceLayerVisible: _traceLayerVisible,
                                onToggleTraceLayer: () => _openTraceWorkspace(),
                                onCollapse: () => setState(
                                  () => _mainToolbarCollapsed = true,
                                ),
                                onActionDoubleTapped: _inspectToolbarAction,
                              ),
                            ),
                          ),
                        ),
                      ),
                      if (_mainToolbarCollapsed && !compactPanels)
                        Positioned(
                          left: 12,
                          top: reserveOverview ? canvasTop : panelTop,
                          child: Material(
                            elevation: 6,
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(10),
                            child: Tooltip(
                              message: 'Show main toolbar',
                              child: TextButton.icon(
                                onPressed: _showMainToolbar,
                                icon: const Icon(Icons.tune),
                                label: const Text('Tools'),
                              ),
                            ),
                          ),
                        ),
                      Positioned(
                        left: !compactPanels &&
                                !_mainToolbarCollapsed &&
                                toolbarsFitSideBySide
                            ? canvasLeftInset + _mainToolbarWidth + 12
                            : canvasLeftInset,
                        right: canvasRightInset,
                        bottom: 12,
                        child: Offstage(
                          offstage: keyboardVisible || compactPanelOpen,
                          child: Align(
                            alignment: Alignment.bottomCenter,
                            child: _quickToolbarCollapsed
                                ? Material(
                                    elevation: 8,
                                    color: Colors.white,
                                    shape: const CircleBorder(),
                                    child: IconButton(
                                      key: const ValueKey(
                                        'show-canvas-quick-toolbar',
                                      ),
                                      tooltip: 'Show quick toolbar',
                                      onPressed: () => setState(
                                        () => _quickToolbarCollapsed = false,
                                      ),
                                      icon: const Icon(Icons.keyboard_arrow_up),
                                    ),
                                  )
                                : _drawingActive
                                    ? Opacity(
                                        key: const ValueKey(
                                          'drawing-essential-controls',
                                        ),
                                        opacity: 0.72,
                                        child: Material(
                                          color: Colors.white,
                                          shape: const StadiumBorder(),
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              if (!compactPanels) IconButton(
                                                tooltip: 'Undo',
                                                icon: const Icon(Icons.undo),
                                                onPressed: _undoLastAction,
                                              ),
                                              if (!compactPanels) IconButton(
                                                tooltip: 'Redo',
                                                icon: const Icon(Icons.redo),
                                                onPressed: _redoStack.isEmpty
                                                    ? null
                                                    : _redoLastAction,
                                              ),
                                              if (compactPanels) editorToolbar(_EditorToolbarPart.save),
                                              IconButton(
                                                tooltip: 'Cancel drawing',
                                                icon: const Icon(Icons.close),
                                                onPressed: _cancelActiveDrawing,
                                              ),
                                              IconButton(
                                                tooltip: 'Finish drawing',
                                                icon: const Icon(Icons.check),
                                                onPressed: _finishWallPath,
                                              ),
                                            ],
                                          ),
                                        ),
                                      )
                                    : CanvasQuickToolbar(
                                        showHistory: !compactPanels,
                                        primarySaveMenu: compactPanels
                                            ? editorToolbar(_EditorToolbarPart.save) : null,
                                        primaryMoreMenu: compactPanels
                                            ? editorToolbar(_EditorToolbarPart.options) : null,
                                        canUndo: _undoStack.isNotEmpty ||
                                            _activeWallStart != null,
                                        canRedo: _redoStack.isNotEmpty,
                                        actions: _quickToolbarActions,
                                        selectedTool: _selectedTool,
                                        selectedMarkerType: _selectedMarkerType,
                                        selectedDrawingPreset:
                                            _selectedDrawingPreset,
                                        onActionSelected:
                                            _activateToolbarAction,
                                        onActionAdded: _addQuickToolbarAction,
                                        onReset: _resetQuickToolbar,
                                        propertiesSelected: _sidePanelMode ==
                                            _SidePanelMode.properties,
                                        layersSelected: _sidePanelMode ==
                                            _SidePanelMode.layers,
                                        onToggleProperties:
                                            _togglePropertiesCollapsed,
                                        onToggleLayers: _toggleLayersPanel,
                                        onDeleteSelection: _deleteSelection,
                                        onUndo: _undoLastAction,
                                        onRedo: _redoLastAction,
                                        onCollapse: () => setState(
                                          () => _quickToolbarCollapsed = true,
                                        ),
                                      ),
                          ),
                        ),
                      ),
                      if (chooseOverlapAvailable && !selectionActionsInOptions)
                        Positioned(
                          right: 12,
                          top: 62,
                          child: Material(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(8),
                            child: TextButton.icon(
                              icon: const Icon(Icons.layers_outlined),
                              label: const Text('Choose overlap'),
                              onPressed: () => _chooseOverlappingObjects(
                                  _lastTapSceneOffset!),
                            ),
                          ),
                        ),
                      if (!compactPanels && !keyboardVisible) Positioned(
                        left: 12,
                        right: 12,
                        top: 8,
                        child: Tooltip(
                          message: _canvasStatus,
                          child: editorToolbar(_EditorToolbarPart.full),
                        ),
                      ),
                      if (changeShapeTypeAvailable && !selectionActionsInOptions)
                        Positioned(
                          top: 62,
                          right: 16,
                          child: ActionChip(
                            avatar: const Icon(Icons.edit_outlined, size: 18),
                            label: Text(
                              'Type: ${_shapes[_selection!.shapeIndex!].preset?.label ?? 'Unclassified'}',
                            ),
                            tooltip: 'Change shape type',
                            onPressed: () => _classifySketch(
                              _selection!.shapeIndex!,
                              editing: true,
                            ),
                          ),
                        ),
                      if (showPropertyLine)
                        Positioned(
                          key: const ValueKey(
                            'property-line-measurement-summary',
                          ),
                          top: traceOverviewShown ? canvasTop : 72,
                          right:
                              _sidePanelMode == null ? 24 : sidePanelWidth + 24,
                          child: IgnorePointer(
                            child: Card(
                              elevation: 5,
                              color: Colors.white,
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 10,
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.end,
                                  children: [
                                    const Text(
                                      'Property Line (acres)',
                                      style: TextStyle(
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(propertyLineSummary),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      if (_sidePanelMode != null)
                        Positioned.fromRect(
                          rect: compactPanels
                              ? dock
                              : Rect.fromLTRB(
                                  constraints.maxWidth - sidePanelWidth - 12,
                                  panelTop,
                                  constraints.maxWidth - 12,
                                  constraints.maxHeight - 82,
                                ),
                          child: _PropertiesSidebar(
                            key: const ValueKey('canvas-inspector-panel'),
                            keyboardVisible: keyboardVisible,
                            panelHeader: compactPanels
                                ? _compactPanelHeader(
                                    _sidePanelMode == _SidePanelMode.layers
                                        ? 'Layers' : 'Properties',
                                    hideTooltip: _sidePanelMode == _SidePanelMode.layers
                                        ? 'Collapse layers' : 'Collapse properties',
                                    onHide: () => setState(() => _sidePanelMode = null))
                                : null,
                            layersOnly: _sidePanelMode == _SidePanelMode.layers,
                            selection: _selection,
                            annotations: _annotations,
                            wallSegments: _wallSegments,
                            shapes: _shapes,
                            freehandStrokes: _freehandStrokes,
                            traces: _traces,
                            layerSettings: _layerSettings,
                            traceLayerVisible: _traceLayerVisible,
                            layersCollapsed: _layersCollapsed,
                            onCollapsePanel: () =>
                                setState(() => _sidePanelMode = null),
                            onToggleLayersCollapsed: _toggleLayersCollapsed,
                            onToggleLayerVisibility: _toggleLayerVisibility,
                            onToggleLayerLock: _toggleLayerLock,
                            onAnnotationLabelChanged: _updateAnnotationLabel,
                            onAnnotationMarkerTypeChanged:
                                _updateAnnotationMarkerType,
                            onAnnotationColorChanged: _updateAnnotationColor,
                            onAnnotationSizeChanged: _updateAnnotationSize,
                            onAnnotationRotationChanged:
                                _updateAnnotationRotation,
                            onAnnotationNoteChanged: _updateAnnotationNote,
                            onTextFontSizeChanged: _updateTextFontSize,
                            onTextBoldChanged: _updateTextBold,
                            onTextItalicChanged: _updateTextItalic,
                            onTextColorChanged: _updateTextColor,
                            onTextBackgroundChanged: _updateTextBackground,
                            onTextBorderChanged: _updateTextBorder,
                            onSetMarkerDefault: _setMarkerDefault,
                            onSetTextDefault: _setTextDefault,
                            onSegmentColorChanged: _updateSegmentColor,
                            onSegmentPatternChanged: _updateSegmentPattern,
                            onSegmentWidthChanged: _updateSegmentWidth,
                            onSegmentArrowChanged: _updateSegmentArrow,
                            onSetLineDefault: _setLineDefault,
                            onFreehandColorChanged: _updateFreehandColor,
                            onFreehandWidthChanged: _updateFreehandWidth,
                            onFreehandOpacityChanged: _updateFreehandOpacity,
                            onSetFreehandDefault: _setFreehandDefault,
                            onShapeNameChanged: _updateShapeName,
                            onShapeFillChanged: _updateShapeFill,
                            onShapeBorderColorChanged: _updateShapeBorderColor,
                            onShapeBorderWidthChanged: _updateShapeBorderWidth,
                            onShapePatternChanged: _updateShapePattern,
                            onShapeFoundationTypeChanged:
                                _updateShapeFoundationType,
                            onSetShapeDefault: _setShapeDefault,
                            onTraceLabelChanged: _updateTraceLabel,
                            onEditTrace: (index) =>
                                _openTraceWorkspace(editIndex: index),
                          ),
                        ),
                      if (traceOverviewShown)
                        Positioned(
                          top: overviewTop,
                          left: overviewLeft,
                          right: overviewRight,
                          height: overviewHeight,
                          child: _MobileTraceSummary(
                              trace: overviewTrace, wide: wideOverview),
                        ),
                      if (attribution != null)
                        Positioned(
                          left: 12,
                          right: 12,
                          bottom: canvasBottomInset - 18,
                          height: 18,
                          child: Text(
                            attribution,
                            key: const ValueKey('canvas-imagery-attribution'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 9, height: 1.2),
                          ),
                        ),
                    ],
                  );
                }),
              ),
            ],
          ),
        ),
      ),
    );
    return UnsavedGraphGuard(
      enabled: _cloudSession == null,
      hasChanges: () =>
          _document.isDirty ||
          _inlineTextAnnotationIndex != null ||
          _inlineTextShapeIndex != null,
      isSaving: () => _publicationInFlight,
      save: _handleGraphFileSaveTapped,
      beforeExit: _finishInlineTextEditing,
      child: scaffold,
    );
  }

  GraphDocument _presentationDocument() => GraphDocument(
        customer: _document.customer,
        wallSegments: _wallSegments,
        shapes: _shapes,
        traces: _traces,
        annotations: _annotations
            .where(
              (annotation) =>
                  annotation.kind == GraphAnnotationKind.marker &&
                  widget.presentationMarkerIds.contains(annotation.id),
            )
            .toList(),
      );

  Future<Uint8List> _capturePresentationPng() async {
    await _lockedLogoReady;
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted || !widget.presentationMode) throw StateError('Unavailable');
    await Future.wait([
      for (final trace in _traces)
        if (trace.imagery != null)
          TraceImageryCache.instance.load(trace.imagery!),
    ]);
    await WidgetsBinding.instance.endOfFrame;
    final boundary =
        _presentationBoundaryKey.currentContext?.findRenderObject()
            as GraphSceneRenderBoundary?;
    if (boundary == null) throw StateError('Not ready');
    // A separate filtered document keeps internal markup out of crop bounds too.
    final presentation = _presentationDocument();
    try {
      return await GraphImageExport.capturePng(
        boundary,
        ExportBoundsCalculator.forDocument(
          presentation,
          canvasSize: _canvasSize,
          treatmentVisible: false,
          photosVisible: false,
          traceVisible: true,
        ),
      );
    } finally {
      presentation.dispose();
    }
  }

  void _fitPresentationInViewport(Size size) {
    final visible =
        widget.completePackagePreview ? _document : _presentationDocument();
    try {
      _transformationController.value = EditorViewport.fit(
        ExportBoundsCalculator.forDocument(visible,
            treatmentVisible: widget.completePackagePreview,
            photosVisible: widget.completePackagePreview),
        Offset.zero & size,
        padding: 12,
      );
    } finally {
      if (!identical(visible, _document)) visible.dispose();
    }
  }

  void _fitPresentationDrawing() {
    final box =
        _canvasViewportKey.currentContext?.findRenderObject() as RenderBox?;
    if (box != null) _fitPresentationInViewport(box.size);
  }

  Widget _buildPresentationView(BuildContext context) {
    final visibleAnnotations = widget.completePackagePreview
        ? _annotations
        : _annotations
            .where(
              (annotation) =>
                  annotation.kind == GraphAnnotationKind.marker &&
                  widget.presentationMarkerIds.contains(annotation.id),
            )
            .toList(growable: false);

    return Scaffold(
      appBar: AppBar(
        toolbarHeight: 40,
        automaticallyImplyLeading: widget.completePackagePreview,
        title: GraphTitle(_document.customer.displayName),
        actions: [
          if (widget.presentationFitToContent)
            IconButton(
                tooltip: 'Fit drawing',
                onPressed: _fitPresentationDrawing,
                icon: const Icon(Icons.fit_screen)),
        ],
      ),
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            _centerCanvasInViewport(constraints.biggest);
            return InteractiveViewer(
              key: _canvasViewportKey,
              transformationController: _transformationController,
              panEnabled: true,
              scaleEnabled: true,
              constrained: false,
              minScale: EditorViewport.minScale,
              maxScale: EditorViewport.maxScale,
              boundaryMargin: EdgeInsets.all(
                _traceLayerVisible && _traces.isNotEmpty
                    ? double.infinity
                    : 1200,
              ),
              child: GraphSceneBoundary(
                key: _presentationBoundaryKey,
                sceneBounds: _sceneBounds,
                child: _CanvasSurface(
                  paintToken: _lockedLogo,
                  beforeGraph: (canvas, size) =>
                      _paintLockedWatermark(canvas, size),
                  canvasSize: _canvasSize,
                  sceneBounds: _sceneBounds,
                  wallSegments: _wallSegments,
                  annotations: visibleAnnotations,
                  shapes: _shapes,
                  freehandStrokes: widget.completePackagePreview
                      ? _freehandStrokes
                      : const <FreehandStroke>[],
                  traces: _traces,
                  draftFreehandPoints: const <GraphPoint>[],
                  previewShapeSegments: const <WallSegment>[],
                  previewShape: null,
                  hiddenSegmentIndexes: _shapeSegmentIndexSet,
                  gridVisible: false,
                  selectedSegmentIndex: null,
                  selectedAnnotationIndex: null,
                  selectedShapeIndex: null,
                  selectedFreehandIndex: null,
                  selectedTraceIndex: null,
                  hoveredSegmentIndex: null,
                  hoveredAnnotationIndex: null,
                  hoveredShapeIndex: null,
                  hoveredFreehandIndex: null,
                  hoveredTraceIndex: null,
                  activeWallStart: null,
                  previewSegment: null,
                  treatmentCalloutTip: null,
                  treatmentCalloutBox: null,
                  activeCalloutKind: null,
                  structureVisible: true,
                  shapesVisible: true,
                  inspectionsVisible: true,
                  treatmentVisible: widget.completePackagePreview,
                  photosVisible: widget.completePackagePreview,
                  traceLayerVisible: true,
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

/// Continuous magnification, separate from the drawing's calibrated scale.
class _CanvasZoomSlider extends StatelessWidget {
  const _CanvasZoomSlider({required this.controller, required this.anchor});

  final TransformationController controller;
  final Offset Function() anchor;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<Matrix4>(
    valueListenable: controller,
    builder: (context, matrix, _) {
      final minimum = math.log(EditorViewport.minScale);
      final range = math.log(EditorViewport.maxScale) - minimum;
      final value = ((math.log(matrix.getMaxScaleOnAxis()) - minimum) / range)
          .clamp(0.0, 1.0);
      return Material(
        elevation: 2,
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        child: SizedBox(
          height: 44,
          child: Row(
            children: [
              Expanded(
                child: CanvasZoomControl(
                  value: value,
                  color: Theme.of(context).colorScheme.primary,
                  onChanged: (position) =>
                      controller.value = EditorViewport.zoomAt(
                        controller.value,
                        anchor(),
                        math.exp(minimum + position * range),
                      ),
                  formatValue: (position) =>
                      '${(math.exp(minimum + position * range) * 100).toStringAsFixed(1)}%',
                ),
              ),
              SizedBox(
                width: 44,
                child: Text(
                  EditorViewport.label(matrix),
                  key: const ValueKey('viewport-zoom-label'),
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}

enum _EditorToolbarPart { full, save, options }

class _TopEditorToolbar extends StatelessWidget {
  const _TopEditorToolbar({
    this.part = _EditorToolbarPart.full,
    this.onToggleLayers,
    this.onDeleteSelection,
    this.quickActions = const [],
    this.onQuickAction,
    this.onResetQuickTools,
    this.onChooseOverlap,
    this.onChangeShapeType,
    required this.drawingRatioLabel,
    required this.onDrawingRatioChanged,
    required this.onLabelSmaller,
    required this.onLabelLarger,
    required this.onFinish,
    required this.finishLabel,
    required this.onClear,
    required this.onSaveGraphFile,
    required this.onEditGraphInformation,
    required this.onExportPdf,
    required this.onExportPng,
    required this.onSavePng,
    required this.onSavePdf,
    required this.onEmailPdf,
    required this.onSaveAndCreateSalesBrainReport,
    required this.onNewWithExistingStructure,
    required this.onZoomIn,
    required this.onZoomOut,
    required this.onResetZoom,
    required this.onFitDrawing,
    required this.gridVisible,
    required this.onToggleGrid,
    required this.snapToGrid,
    required this.onToggleSnapToGrid,
    required this.scaleLabel,
    required this.onScaleChanged,
  });

  final _EditorToolbarPart part;
  final VoidCallback? onToggleLayers;
  final VoidCallback? onDeleteSelection;
  final List<CanvasToolbarAction> quickActions;
  final ValueChanged<CanvasToolbarAction>? onQuickAction;
  final VoidCallback? onResetQuickTools;
  final VoidCallback? onChooseOverlap;
  final VoidCallback? onChangeShapeType;
  final String drawingRatioLabel;
  final ValueChanged<String> onDrawingRatioChanged;
  final VoidCallback onLabelSmaller;
  final VoidCallback onLabelLarger;
  final VoidCallback onFinish;
  final String finishLabel;
  final VoidCallback onClear;
  final VoidCallback onSaveGraphFile;
  final VoidCallback onEditGraphInformation;
  final VoidCallback onExportPdf;
  final VoidCallback onExportPng;
  final VoidCallback onSavePng;
  final VoidCallback onSavePdf;
  final VoidCallback onEmailPdf;
  final VoidCallback onSaveAndCreateSalesBrainReport;
  final VoidCallback onNewWithExistingStructure;
  final VoidCallback onZoomIn;
  final VoidCallback onZoomOut;
  final VoidCallback onResetZoom;
  final VoidCallback onFitDrawing;
  final bool gridVisible;
  final VoidCallback onToggleGrid;
  final bool snapToGrid;
  final VoidCallback onToggleSnapToGrid;
  final String scaleLabel;
  final ValueChanged<double> onScaleChanged;

  @override
  Widget build(BuildContext context) {
    // The fully labelled desktop toolbar exceeds common tablet and compact
    // laptop widths. The icon treatment also fits phones without scrolling.
    final mobile = MediaQuery.sizeOf(context).width < 1120;
    final fileMenu = PopupMenuButton<_EditorFileAction>(
      tooltip: 'Save and share',
      onSelected: (action) => switch (action) {
        _EditorFileAction.editGraphInformation => onEditGraphInformation(),
        _EditorFileAction.saveGraphFile => onSaveGraphFile(),
        _EditorFileAction.exportPdf => onExportPdf(),
        _EditorFileAction.exportPng => onExportPng(),
        _EditorFileAction.savePng => onSavePng(),
        _EditorFileAction.savePdf => onSavePdf(),
        _EditorFileAction.emailPdf => onEmailPdf(),
        _EditorFileAction.saveAndCreateSalesBrainReport =>
          onSaveAndCreateSalesBrainReport(),
        _EditorFileAction.newWithExistingStructure =>
          onNewWithExistingStructure(),
      },
      itemBuilder: (context) => [
        if (part == _EditorToolbarPart.save)
          const PopupMenuItem(
            value: _EditorFileAction.editGraphInformation,
            child: ListTile(
              leading: Icon(Icons.contact_page_outlined),
              title: Text('Edit Graph Information'),
            ),
          ),
        const PopupMenuItem(
          enabled: false,
          height: 28,
          child: Text(
            'SAVE TO OPS BRAIN',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.bold,
              color: Colors.black54,
            ),
          ),
        ),
        const PopupMenuItem(
          value: _EditorFileAction.saveGraphFile,
          child: ListTile(
            leading: Icon(Icons.save_outlined),
            title: Text(
              'Save Graph to BugMan Graphs',
              maxLines: 2,
              softWrap: true,
            ),
          ),
        ),
        const PopupMenuDivider(),
        const PopupMenuItem(
          enabled: false,
          height: 28,
          child: Text(
            'EXPORT FILE',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.bold,
              color: Colors.black54,
            ),
          ),
        ),
        const PopupMenuItem(
          value: _EditorFileAction.savePng,
          child: ListTile(
            leading: Icon(Icons.image_outlined),
            title: Text('Save PNG…'),
          ),
        ),
        const PopupMenuItem(
          value: _EditorFileAction.savePdf,
          child: ListTile(
            leading: Icon(Icons.picture_as_pdf_outlined),
            title: Text('Save PDF…'),
          ),
        ),
        const PopupMenuItem(
          value: _EditorFileAction.emailPdf,
          child: ListTile(
            leading: Icon(Icons.email_outlined),
            title: Text('Email PDF…'),
          ),
        ),
        const PopupMenuDivider(),
        const PopupMenuItem(
          value: _EditorFileAction.newWithExistingStructure,
          child: ListTile(
            leading: Icon(Icons.difference_outlined),
            title: Text('Copy Structure to New Graph'),
          ),
        ),
      ],
      child: mobile
          ? Container(
              width: 48,
              constraints: const BoxConstraints(minHeight: 56),
              child: part == _EditorToolbarPart.save
                  ? const Column(
                      mainAxisSize: MainAxisSize.min,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          Icons.save_outlined,
                          size: 23,
                          applyTextScaling: false,
                        ),
                        Text(
                          'Save',
                          style: TextStyle(
                            fontFamily: 'Bitter',
                            fontSize: 10,
                            height: 1.1,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    )
                  : const Icon(Icons.ios_share),
            )
          : const Padding(
              padding: EdgeInsets.symmetric(horizontal: 4),
              child: Row(
                children: [
                  Icon(Icons.ios_share, size: 18),
                  Icon(Icons.arrow_drop_down),
                ],
              ),
            ),
    );
    final optionsMenu = PopupMenuButton<Object>(
      tooltip: 'Canvas options',
      onSelected: (action) {
        if (action is CanvasToolbarAction) {
          onQuickAction?.call(action);
          return;
        }
        switch (action as _EditorOptionAction) {
          case _EditorOptionAction.resetQuickTools:
            onResetQuickTools?.call();
          case _EditorOptionAction.layers:
            onToggleLayers?.call();
          case _EditorOptionAction.deleteSelection:
            onDeleteSelection?.call();
          case _EditorOptionAction.chooseOverlap:
            onChooseOverlap?.call();
          case _EditorOptionAction.changeShapeType:
            onChangeShapeType?.call();
          case _EditorOptionAction.smallerLabels:
            onLabelSmaller();
          case _EditorOptionAction.largerLabels:
            onLabelLarger();
          case _EditorOptionAction.clearGraph:
            onClear();
          case _EditorOptionAction.resetZoom:
            onResetZoom();
          case _EditorOptionAction.fitDrawing:
            onFitDrawing();
          case _EditorOptionAction.scale1:
            onDrawingRatioChanged('1:1');
          case _EditorOptionAction.scale2:
            onDrawingRatioChanged('2:1');
          case _EditorOptionAction.scale3:
            onDrawingRatioChanged('3:1');
          case _EditorOptionAction.scale4:
            onDrawingRatioChanged('4:1');
          case _EditorOptionAction.scale10:
            onDrawingRatioChanged('10:1');
          case _EditorOptionAction.grid:
            onToggleGrid();
          case _EditorOptionAction.snapGrid:
            onToggleSnapToGrid();
        }
      },
      itemBuilder: (context) => [
        if (part == _EditorToolbarPart.options) ...[
          const PopupMenuItem(
            value: _EditorOptionAction.layers,
            child: ListTile(
              leading: Icon(Icons.layers_outlined),
              title: Text('Layers'),
            ),
          ),
          const PopupMenuItem(
            value: _EditorOptionAction.deleteSelection,
            child: ListTile(
              leading: Icon(Icons.delete_outline),
              title: Text('Delete selection'),
            ),
          ),
          for (final action in quickActions)
            if (action.tool != CanvasTool.select &&
                action.tool != CanvasTool.pan)
              PopupMenuItem<Object>(
                value: action,
                child: ListTile(
                  leading: Icon(action.icon),
                  title: Text(action.label),
                ),
              ),
          if (quickActions.length > 2)
            const PopupMenuItem(
              value: _EditorOptionAction.resetQuickTools,
              child: Text('Reset quick toolbar'),
            ),
          const PopupMenuDivider(),
        ],
        if (onChooseOverlap != null)
          const PopupMenuItem(
            value: _EditorOptionAction.chooseOverlap,
            child: Text('Choose overlap'),
          ),
        if (onChangeShapeType != null)
          const PopupMenuItem(
            value: _EditorOptionAction.changeShapeType,
            child: Text('Change shape type'),
          ),
        CheckedPopupMenuItem(
          value: _EditorOptionAction.grid,
          checked: gridVisible,
          child: const Text('Grid'),
        ),
        CheckedPopupMenuItem(
          value: _EditorOptionAction.snapGrid,
          checked: snapToGrid,
          child: const Text('Snap to grid'),
        ),
        const PopupMenuItem(
          value: _EditorOptionAction.clearGraph,
          child: Text('Clear Graph'),
        ),
        const PopupMenuItem(
          value: _EditorOptionAction.resetZoom,
          child: Text('Reset zoom to 100%'),
        ),
        const PopupMenuItem(
          value: _EditorOptionAction.fitDrawing,
          child: Text('Fit drawing'),
        ),
        const PopupMenuItem(
          value: _EditorOptionAction.smallerLabels,
          child: Text('Smaller labels'),
        ),
        const PopupMenuItem(
          value: _EditorOptionAction.largerLabels,
          child: Text('Larger labels'),
        ),
        const PopupMenuDivider(),
        const PopupMenuItem(
          enabled: false,
          child: Text('Drawing ratio — feet per grid square'),
        ),
        for (final entry in const {
          _EditorOptionAction.scale1: '1:1',
          _EditorOptionAction.scale2: '2:1',
          _EditorOptionAction.scale3: '3:1',
          _EditorOptionAction.scale4: '4:1',
          _EditorOptionAction.scale10: '10:1',
        }.entries)
          CheckedPopupMenuItem(
            value: entry.key,
            checked: drawingRatioLabel == entry.value,
            child: Text(entry.value),
          ),
      ],
      child: mobile
          ? SizedBox(
              width: 48,
              height: 48,
              child: Icon(
                part == _EditorToolbarPart.options
                    ? Icons.more_horiz
                    : Icons.display_settings_outlined,
              ),
            )
          : const Padding(
              padding: EdgeInsets.symmetric(horizontal: 4),
              child: Row(
                children: [
                  Icon(Icons.display_settings_outlined, size: 18),
                  SizedBox(width: 5),
                  Text('Options'),
                  Icon(Icons.arrow_drop_down),
                ],
              ),
            ),
    );
    if (part == _EditorToolbarPart.save) return fileMenu;
    if (part == _EditorToolbarPart.options) return optionsMenu;
    return Material(
      elevation: 2,
      shadowColor: Colors.black.withValues(alpha: .12),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: Color(0xFFE6E1E4)),
      ),
      color: Colors.white,
      child: SizedBox(
        height: 48,
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Row(
            children: [
              fileMenu,
              _IconOnlyButton(
                  icon: Icons.contact_page_outlined,
                  tooltip: 'Edit Graph Information',
                  onPressed: onEditGraphInformation,
                ),
              _IconOnlyButton(
                icon: Icons.remove,
                tooltip: 'Zoom out',
                onPressed: onZoomOut,
              ),
              PopupMenuButton<double>(
                tooltip: 'Zoom percentage',
                constraints: const BoxConstraints(maxHeight: 380),
                onSelected: onScaleChanged,
                itemBuilder: (context) => [
                  for (final percent in EditorViewport.percentages)
                    CheckedPopupMenuItem<double>(
                      value: percent,
                      checked: scaleLabel == '${percent.round()}%',
                      child: Text('${percent.round()}%'),
                    ),
                ],
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Row(
                    children: [
                      Text(
                        scaleLabel,
                        key: const ValueKey('viewport-zoom-label'),
                      ),
                      const Icon(Icons.arrow_drop_down, size: 18),
                    ],
                  ),
                ),
              ),
              _IconOnlyButton(
                icon: Icons.add,
                tooltip: 'Zoom in',
                onPressed: onZoomIn,
              ),
              if (!mobile)
                _IconOnlyButton(
                  icon: Icons.fit_screen,
                  tooltip: 'Fit drawing',
                  onPressed: onFitDrawing,
                ),
              if (!mobile)
                _IconOnlyButton(
                  icon: Icons.restart_alt,
                  tooltip: 'Reset zoom to 100%',
                  onPressed: onResetZoom,
                ),
              if (!mobile) const _ToolbarDivider(),
              if (!mobile)
                _TopButton(
                  icon: Icons.done,
                  label: finishLabel,
                  onPressed: onFinish,
                ),
              if (!mobile)
                _TopButton(
                  icon: Icons.delete_outline,
                  label: 'Clear Graph',
                  onPressed: onClear,
                ),
              if (!mobile) const _ToolbarDivider(),
              optionsMenu,
            ],
          ),
        ),
      ),
    );
  }
}

class _TopButton extends StatelessWidget {
  const _TopButton({
    required this.icon,
    required this.label,
    required this.onPressed,
  });

  final IconData icon;
  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return TextButton.icon(
      onPressed: onPressed,
      icon: Icon(icon, size: 18),
      label: Text(label),
      style: TextButton.styleFrom(
        minimumSize: Size.zero,
        padding: const EdgeInsets.symmetric(horizontal: 5),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        visualDensity: VisualDensity.compact,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
      ),
    );
  }
}

class _IconOnlyButton extends StatelessWidget {
  const _IconOnlyButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      excludeFromSemantics: true,
      child: IconButton(
        constraints: const BoxConstraints.tightFor(width: 48, height: 48),
        visualDensity: VisualDensity.standard,
        onPressed: onPressed,
        icon: Icon(icon, size: 18, semanticLabel: tooltip),
      ),
    );
  }
}

class _ToolbarDivider extends StatelessWidget {
  const _ToolbarDivider();

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 1,
      height: 24,
      margin: const EdgeInsets.symmetric(horizontal: 6),
      color: const Color(0xFFE3E0D8),
    );
  }
}

class _MobileTraceSummary extends StatelessWidget {
  const _MobileTraceSummary({required this.trace, required this.wide});
  final bool wide;
  final TraceGeometry trace;

  @override
  Widget build(BuildContext context) {
    final total =
        MeasurementService.geodesicAreaSquareMeters(trace.geoPoints) /
            4046.8564224;
    final excluded =
        TraceAreaService.excludedSquareMeters(trace) / 4046.8564224;
    final net = TraceAreaService.netSquareMeters(trace) / 4046.8564224;
    return Semantics(
      label:
          '${trace.label}. Net yard: ${MeasurementFormat.acres(net)}. Total: ${MeasurementFormat.acres(total)}. Excluded: ${MeasurementFormat.acres(excluded)}.',
      container: true,
      child: ExcludeSemantics(
          child: Material(
        key: const ValueKey('mobile-trace-summary'),
        color: Colors.white,
        borderRadius: BorderRadius.circular(8),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Row(children: [
            Expanded(
                child: Text(trace.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 12, fontWeight: FontWeight.w600))),
            const SizedBox(width: 8),
            if (wide)
              Text('Net yard: ${MeasurementFormat.acres(net)}',
                  style: const TextStyle(
                      fontSize: 14,
                      height: 1.1,
                      fontWeight: FontWeight.w800)),
            if (wide) const SizedBox(width: 12),
            Flexible(
                flex: 2,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    if (!wide)
                      Text('Net yard: ${MeasurementFormat.acres(net)}',
                          maxLines: 1,
                          style: const TextStyle(
                              fontSize: 14,
                              height: 1.1,
                              fontWeight: FontWeight.w800)),
                    Text(
                        'Total: ${MeasurementFormat.acres(total)} · Excluded: ${MeasurementFormat.acres(excluded)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 10, height: 1.1)),
                  ],
                )),
          ]),
        ),
      )),
    );
  }
}

class _PropertiesSidebar extends StatelessWidget {
  const _PropertiesSidebar({
    super.key,
    this.panelHeader,
    this.keyboardVisible = false,
    required this.layersOnly,
    required this.selection,
    required this.annotations,
    required this.wallSegments,
    required this.shapes,
    required this.freehandStrokes,
    required this.traces,
    required this.layerSettings,
    required this.traceLayerVisible,
    required this.layersCollapsed,
    required this.onCollapsePanel,
    required this.onToggleLayersCollapsed,
    required this.onToggleLayerVisibility,
    required this.onToggleLayerLock,
    required this.onAnnotationLabelChanged,
    required this.onAnnotationMarkerTypeChanged,
    required this.onAnnotationColorChanged,
    required this.onAnnotationSizeChanged,
    required this.onAnnotationRotationChanged,
    required this.onAnnotationNoteChanged,
    required this.onTextFontSizeChanged,
    required this.onTextBoldChanged,
    required this.onTextItalicChanged,
    required this.onTextColorChanged,
    required this.onTextBackgroundChanged,
    required this.onTextBorderChanged,
    required this.onSetMarkerDefault,
    required this.onSetTextDefault,
    required this.onSegmentColorChanged,
    required this.onSegmentPatternChanged,
    required this.onSegmentWidthChanged,
    required this.onSegmentArrowChanged,
    required this.onSetLineDefault,
    required this.onFreehandColorChanged,
    required this.onFreehandWidthChanged,
    required this.onFreehandOpacityChanged,
    required this.onSetFreehandDefault,
    required this.onShapeNameChanged,
    required this.onShapeFillChanged,
    required this.onShapeBorderColorChanged,
    required this.onShapeBorderWidthChanged,
    required this.onShapePatternChanged,
    required this.onShapeFoundationTypeChanged,
    required this.onSetShapeDefault,
    required this.onTraceLabelChanged,
    required this.onEditTrace,
  });

  final bool layersOnly;
  final Widget? panelHeader;
  final bool keyboardVisible;
  final _Selection? selection;
  final List<GraphAnnotation> annotations;
  final List<WallSegment> wallSegments;
  final List<GraphShape> shapes;
  final List<FreehandStroke> freehandStrokes;
  final List<TraceGeometry> traces;
  final Map<_GraphLayer, _LayerSettings> layerSettings;
  final bool traceLayerVisible;
  final bool layersCollapsed;
  final VoidCallback onCollapsePanel;
  final VoidCallback onToggleLayersCollapsed;
  final ValueChanged<_GraphLayer> onToggleLayerVisibility;
  final ValueChanged<_GraphLayer> onToggleLayerLock;
  final void Function(int index, String label) onAnnotationLabelChanged;
  final void Function(int index, GraphMarkerType markerType)
      onAnnotationMarkerTypeChanged;
  final void Function(int index, Color color) onAnnotationColorChanged;
  final void Function(int index, double size) onAnnotationSizeChanged;
  final void Function(int index, double rotationDegrees)
      onAnnotationRotationChanged;
  final void Function(int index, String note) onAnnotationNoteChanged;
  final void Function(int index, double fontSize) onTextFontSizeChanged;
  final void Function(int index, bool bold) onTextBoldChanged;
  final void Function(int index, bool italic) onTextItalicChanged;
  final void Function(int index, Color color) onTextColorChanged;
  final void Function(int index, Color color) onTextBackgroundChanged;
  final void Function(int index, Color color) onTextBorderChanged;
  final ValueChanged<int> onSetMarkerDefault;
  final ValueChanged<int> onSetTextDefault;
  final void Function(int index, Color color) onSegmentColorChanged;
  final void Function(int index, LinePattern pattern) onSegmentPatternChanged;
  final void Function(int index, double strokeWidth) onSegmentWidthChanged;
  final void Function(int index, bool hasArrow) onSegmentArrowChanged;
  final ValueChanged<int> onSetLineDefault;
  final void Function(int index, Color color) onFreehandColorChanged;
  final void Function(int index, double strokeWidth) onFreehandWidthChanged;
  final void Function(int index, double opacity) onFreehandOpacityChanged;
  final ValueChanged<int> onSetFreehandDefault;
  final void Function(int index, String name) onShapeNameChanged;
  final void Function(int index, Color? fillColor) onShapeFillChanged;
  final void Function(int index, Color borderColor) onShapeBorderColorChanged;
  final void Function(int index, double borderWidth) onShapeBorderWidthChanged;
  final void Function(int index, GraphShapePattern pattern)
      onShapePatternChanged;
  final void Function(int index, StructureFoundationType foundationType)
      onShapeFoundationTypeChanged;
  final ValueChanged<int> onSetShapeDefault;
  final void Function(int index, String label) onTraceLabelChanged;
  final ValueChanged<int> onEditTrace;

  @override
  Widget build(BuildContext context) {
    if (layersOnly) {
      return Material(
        elevation: 6,
        borderRadius: BorderRadius.circular(8),
        color: Colors.white,
        child: Padding(
          padding: EdgeInsets.all(panelHeader == null ? 12 : 8),
          child: Column(
            children: [
              panelHeader ?? Row(
                children: [
                  Expanded(
                    child: Text(
                      'Layers',
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w900,
                          ),
                    ),
                  ),
                  _hidePanelButton('Collapse layers'),
                ],
              ),
              Expanded(
                child: _LayersPanel(
                  wallCount: wallSegments.length,
                  shapeCount: shapes
                      .where(
                        (shape) =>
                            shape.preset != GraphDrawingPreset.treatmentArea,
                      )
                      .length,
                  inspectionCount: annotations
                      .where(
                        (item) =>
                            item.kind != GraphAnnotationKind.photo &&
                            !(item.kind == GraphAnnotationKind.marker &&
                                (isTreatmentMarker(item.markerType) ||
                                    utilityMarkerTypes.contains(
                                      item.markerType,
                                    ))),
                      )
                      .length,
                  treatmentCount: annotations
                          .where(
                            (item) =>
                                item.kind == GraphAnnotationKind.marker &&
                                isTreatmentMarker(item.markerType),
                          )
                          .length +
                      shapes
                          .where(
                            (shape) =>
                                shape.preset ==
                                GraphDrawingPreset.treatmentArea,
                          )
                          .length,
                  photoCount: annotations
                      .where((item) => item.kind == GraphAnnotationKind.photo)
                      .length,
                  layerSettings: layerSettings,
                  traceLayerVisible: traceLayerVisible,
                  onToggleVisibility: onToggleLayerVisibility,
                  onToggleLock: onToggleLayerLock,
                ),
              ),
            ],
          ),
        ),
      );
    }
    return Material(
      elevation: 6,
      borderRadius: BorderRadius.circular(8),
      color: Colors.white,
      child: Padding(
        padding: EdgeInsets.all(panelHeader == null ? 12 : 8),
        child: Column(
          children: [
            panelHeader ?? Row(
              children: [
                Expanded(
                  child: Text(
                    'Properties',
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(
                      context,
                    ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w900),
                  ),
                ),
                _hidePanelButton('Collapse properties'),
              ],
            ),
            const SizedBox(height: 4),
            Expanded(child: _buildContent(context)),
          ],
        ),
      ),
    );
  }

  Widget _hidePanelButton(String tooltip) => Tooltip(
    message: tooltip,
    child: OutlinedButton.icon(
      onPressed: onCollapsePanel,
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(80, 44),
        visualDensity: VisualDensity.standard,
      ),
      icon: const Icon(Icons.close, size: 20),
      label: const Text('Hide'),
    ),
  );

  Widget _buildContent(BuildContext context) {
    final currentSelection = selection;

    if (currentSelection == null) {
      if (MediaQuery.sizeOf(context).shortestSide < 600) {
        return ListView(children: const [Text('Select an object to edit its properties.')]);
      }
      return _InspectorSection(
        title: 'Properties',
        children: [
          Text(
            'Select an object to edit its properties.',
            style: Theme.of(context).textTheme.bodyMedium,
          ),
          const SizedBox(height: 12),
          const _InspectorValue(label: 'Editor', value: 'Drawings mode'),
        ],
      );
    }

    if (currentSelection.traceIndex case final index?
        when index < traces.length) {
      final trace = traces[index];
      final measurement = MeasurementService.measureTrace(
        trace,
        status: MeasurementAccuracyStatus.estimated,
      );
      final traceLocked = _isLayerLocked(_GraphLayer.trace);
      final compact = MediaQuery.sizeOf(context).shortestSide < 600;
      final editMapButton = Tooltip(
        message: 'Edit Map Points',
        child: FilledButton.icon(
          onPressed: traceLocked ? null : () => onEditTrace(index),
          style: compact
              ? FilledButton.styleFrom(
                  minimumSize: const Size(0, 48),
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                )
              : null,
          icon: const Icon(Icons.edit_location_alt_outlined),
          label: Text(
            compact ? 'Edit map' : 'Edit Map Points',
            style: compact
                ? const TextStyle(fontFamily: 'Bitter', fontSize: 12)
                : null,
          ),
        ),
      );
      final labelField = TextFormField(
        key: ValueKey('trace-$index'),
        initialValue: trace.label,
        decoration: InputDecoration(
          labelText: 'Label',
          isDense: compact,
          contentPadding: compact
              ? const EdgeInsets.symmetric(horizontal: 12, vertical: 10)
              : null,
        ),
        textInputAction: TextInputAction.done,
        onFieldSubmitted: (_) => FocusManager.instance.primaryFocus?.unfocus(),
        enabled: !traceLocked,
        onChanged: traceLocked
            ? null
            : (value) => onTraceLabelChanged(index, value),
      );
      final measurements = <Widget>[
        _InspectorValue(
          label: 'Corners',
          value: trace.canvasPoints.length.toString(),
        ),
        const SizedBox(height: 8),
        _InspectorValue(
          label: 'Perimeter',
          value: MeasurementFormat.linearFeet(measurement.linearFeet),
        ),
        const SizedBox(height: 8),
        _InspectorValue(
          label: 'Total area',
          value:
              '${MeasurementFormat.acres(measurement.acres)} (${MeasurementFormat.squareFeet(measurement.squareFeet)})',
        ),
        _InspectorValue(
          label: 'Excluded area',
          value: MeasurementFormat.acres(
            TraceAreaService.excludedSquareMeters(trace) / 4046.8564224,
          ),
        ),
        _InspectorValue(
          label: 'Net yard area',
          value:
              '${MeasurementFormat.acres(TraceAreaService.netSquareMeters(trace) / 4046.8564224)} (${MeasurementFormat.squareFeet(TraceAreaService.netSquareMeters(trace) * 10.763910416709722)})',
        ),
        ExpandableActionCard(
          title: 'Edge measurements',
          subtitle: 'Every edge, including hidden short labels',
          icon: Icons.straighten,
          children: [
            for (
              var edge = 0;
              edge <
                  (trace.closed
                      ? trace.geoPoints.length
                      : trace.geoPoints.length - 1);
              edge++
            )
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Wrap(
                  spacing: 12,
                  runSpacing: 4,
                  alignment: WrapAlignment.spaceBetween,
                  children: [
                    Text('Edge ${edge + 1}'),
                    Text(
                      MeasurementFormat.linearFeet(
                        MeasurementService.geodesicDistanceMeters(
                              trace.geoPoints[edge],
                              trace.geoPoints[(edge + 1) %
                                  trace.geoPoints.length],
                            ) *
                            3.280839895013123,
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
        if (!compact) ...[const SizedBox(height: 12), editMapButton],
        const SizedBox(height: 8),
        Text(
          traceLocked
              ? 'Unlock the Trace layer to edit this outline.'
              : 'Drag the blue corner handles on the canvas, or edit the '
                    'original points on the map.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ];
      return _InspectorSection(
        title: compact ? '' : 'Trace Properties',
        children: [
          if (compact)
            Row(
              children: [
                Expanded(child: labelField),
                const SizedBox(width: 8),
                editMapButton,
              ],
            )
          else
            labelField,
          const SizedBox(height: 10),
          if (compact)
            Offstage(
              offstage: keyboardVisible,
              child: ExpansionTile(
                key: const ValueKey('trace-measurements'),
                maintainState: true,
                minTileHeight: 44,
                dense: true,
                tilePadding: EdgeInsets.zero,
                childrenPadding: const EdgeInsets.only(right: 4, bottom: 4),
                title: Text(
                  'Measurements',
                  style: Theme.of(
                    context,
                  ).textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                ),
                children: measurements,
              ),
            )
          else
            ...measurements,
        ],
      );
    }
    if (currentSelection.annotationIndex case final index?
        when index < annotations.length) {
      final annotation = annotations[index];
      final annotationLocked = _isLayerLocked(_layerForAnnotation(annotation));
      return _InspectorSection(
        title: 'Item Properties',
        children: [
          _InspectorValue(label: 'Type', value: annotation.kind.name),
          const SizedBox(height: 10),
          if (annotation.kind == GraphAnnotationKind.marker) ...[
            DropdownButtonFormField<GraphMarkerType>(
              initialValue: annotation.markerType,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Marker type'),
              items: GraphMarkerType.values
                  .where(
                    (type) =>
                        type.availableForNewPlacement ||
                        type == annotation.markerType,
                  )
                  .map(
                    (type) => DropdownMenuItem(
                      value: type,
                      child: Text(type.label, overflow: TextOverflow.ellipsis),
                    ),
                  )
                  .toList(),
              onChanged: annotationLocked
                  ? null
                  : (value) {
                      if (value != null) {
                        onAnnotationMarkerTypeChanged(index, value);
                      }
                    },
            ),
            const SizedBox(height: 10),
            _MarkerColorPickerField(
              color: annotation.color ?? annotation.markerType.defaultColor,
              enabled: !annotationLocked,
              onColorChanged: (color) => onAnnotationColorChanged(index, color),
            ),
            const SizedBox(height: 10),
            _LabeledSlider(
              label: 'Size',
              value: annotation.size,
              min: 0.7,
              max: 1.8,
              enabled: !annotationLocked,
              onChanged: (value) => onAnnotationSizeChanged(index, value),
            ),
            _LabeledSlider(
              label: 'Rotation',
              value: annotation.rotationDegrees,
              min: 0,
              max: 360,
              enabled: !annotationLocked,
              onChanged: (value) => onAnnotationRotationChanged(index, value),
            ),
          ],
          if (annotation.kind == GraphAnnotationKind.text) ...[
            _LabeledSlider(
              label: 'Font',
              value: annotation.fontSize,
              min: 10,
              max: 32,
              enabled: !annotationLocked,
              onChanged: (value) => onTextFontSizeChanged(index, value),
            ),
            Wrap(
              spacing: 8,
              children: [
                FilterChip(
                  label: const Text('Bold'),
                  selected: annotation.bold,
                  onSelected: annotationLocked
                      ? null
                      : (value) => onTextBoldChanged(index, value),
                ),
                FilterChip(
                  label: const Text('Italic'),
                  selected: annotation.italic,
                  onSelected: annotationLocked
                      ? null
                      : (value) => onTextItalicChanged(index, value),
                ),
              ],
            ),
            const SizedBox(height: 10),
            DropdownButtonFormField<_MarkerColorChoice>(
              initialValue: _markerColorChoiceForColor(annotation.textColor),
              decoration: const InputDecoration(labelText: 'Text color'),
              items: _MarkerColorChoice.values
                  .map(
                    (choice) => DropdownMenuItem(
                      value: choice,
                      child: _ColorChoiceLabel(
                        label: choice.label,
                        color: choice.color,
                      ),
                    ),
                  )
                  .toList(),
              onChanged: annotationLocked
                  ? null
                  : (choice) {
                      if (choice != null) {
                        onTextColorChanged(index, choice.color);
                      }
                    },
            ),
            const SizedBox(height: 10),
            DropdownButtonFormField<_ShapeFillChoice>(
              initialValue: _fillChoiceForColor(annotation.backgroundColor),
              decoration: const InputDecoration(labelText: 'Background'),
              items: _ShapeFillChoice.values
                  .where((choice) => choice.color != null)
                  .map(
                    (choice) => DropdownMenuItem(
                      value: choice,
                      child: _ColorChoiceLabel(
                        label: choice.label,
                        color: choice.color,
                      ),
                    ),
                  )
                  .toList(),
              onChanged: annotationLocked
                  ? null
                  : (choice) {
                      if (choice?.color != null) {
                        onTextBackgroundChanged(index, choice!.color!);
                      }
                    },
            ),
            const SizedBox(height: 10),
            DropdownButtonFormField<_MarkerColorChoice>(
              initialValue: _markerColorChoiceForColor(annotation.borderColor),
              decoration: const InputDecoration(labelText: 'Border'),
              items: _MarkerColorChoice.values
                  .map(
                    (choice) => DropdownMenuItem(
                      value: choice,
                      child: _ColorChoiceLabel(
                        label: choice.label,
                        color: choice.color,
                      ),
                    ),
                  )
                  .toList(),
              onChanged: annotationLocked
                  ? null
                  : (choice) {
                      if (choice != null) {
                        onTextBorderChanged(index, choice.color);
                      }
                    },
            ),
            const SizedBox(height: 10),
            OutlinedButton(
              onPressed:
                  annotationLocked ? null : () => onSetTextDefault(index),
              child: const Text('Set as Default'),
            ),
            const SizedBox(height: 10),
          ],
          TextFormField(
            key: ValueKey('annotation-$index'),
            initialValue: annotation.label,
            decoration: const InputDecoration(labelText: 'Label'),
            enabled: !annotationLocked,
            onChanged: annotationLocked
                ? null
                : (value) => onAnnotationLabelChanged(index, value),
          ),
          const SizedBox(height: 10),
          TextFormField(
            key: ValueKey('annotation-note-$index'),
            initialValue: annotation.note,
            decoration: const InputDecoration(labelText: 'Notes'),
            enabled: !annotationLocked,
            maxLines: 2,
            onChanged: annotationLocked
                ? null
                : (value) => onAnnotationNoteChanged(index, value),
          ),
          if (annotation.kind == GraphAnnotationKind.marker) ...[
            const SizedBox(height: 10),
            OutlinedButton(
              onPressed:
                  annotationLocked ? null : () => onSetMarkerDefault(index),
              child: const Text('Set as Default'),
            ),
          ],
          const SizedBox(height: 10),
          _InspectorValue(
            label: 'Position',
            value:
                '${annotation.point.x.round()}, ${annotation.point.y.round()}',
          ),
        ],
      );
    }

    if (currentSelection.segmentIndex case final index?
        when index < wallSegments.length) {
      final segment = wallSegments[index];
      final structureLocked = _isLayerLocked(_GraphLayer.structure);
      return _InspectorSection(
        title: 'Line Properties',
        children: [
          _InspectorValue(
            label: 'Type',
            value: segment.hasArrow
                ? 'Arrow'
                : segment.isCurve
                    ? 'Curve'
                    : 'Straight line',
          ),
          const SizedBox(height: 10),
          DropdownButtonFormField<_MarkerColorChoice>(
            initialValue: _markerColorChoiceForColor(segment.color),
            decoration: const InputDecoration(labelText: 'Color'),
            items: _MarkerColorChoice.values
                .map(
                  (choice) => DropdownMenuItem(
                    value: choice,
                    child: _ColorChoiceLabel(
                      label: choice.label,
                      color: choice.color,
                    ),
                  ),
                )
                .toList(),
            onChanged: structureLocked
                ? null
                : (choice) {
                    if (choice != null) {
                      onSegmentColorChanged(index, choice.color);
                    }
                  },
          ),
          const SizedBox(height: 10),
          DropdownButtonFormField<LinePattern>(
            initialValue: segment.pattern,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Line style'),
            items: LinePattern.values
                .map(
                  (pattern) => DropdownMenuItem(
                    value: pattern,
                    child: Text(pattern.label),
                  ),
                )
                .toList(),
            onChanged: structureLocked
                ? null
                : (pattern) {
                    if (pattern != null) {
                      onSegmentPatternChanged(index, pattern);
                    }
                  },
          ),
          _LabeledSlider(
            label: 'Width',
            value: segment.strokeWidth,
            min: 2,
            max: 10,
            enabled: !structureLocked,
            onChanged: (value) => onSegmentWidthChanged(index, value),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Arrow head'),
            value: segment.hasArrow,
            onChanged: structureLocked
                ? null
                : (value) => onSegmentArrowChanged(index, value),
          ),
          OutlinedButton(
            onPressed: structureLocked ? null : () => onSetLineDefault(index),
            child: const Text('Set as Default'),
          ),
          if (!segment.hasArrow) ...[
            const SizedBox(height: 8),
            _InspectorValue(label: 'Length', value: segment.measurementLabel),
          ],
          const SizedBox(height: 8),
          _InspectorValue(
            label: 'Start',
            value: '${segment.start.x.round()}, ${segment.start.y.round()}',
          ),
          const SizedBox(height: 8),
          _InspectorValue(
            label: 'End',
            value: '${segment.end.x.round()}, ${segment.end.y.round()}',
          ),
        ],
      );
    }

    if (currentSelection.shapeIndex case final index?
        when index < shapes.length) {
      final shape = shapes[index];
      final shapeLocked = _isLayerLocked(_GraphLayer.shapes);
      return _InspectorSection(
        title: 'Shape Properties',
        children: [
          _InspectorValue(
            label: 'Preset',
            value: shape.preset?.label ?? 'Custom',
          ),
          const SizedBox(height: 10),
          if (shape.preset == GraphDrawingPreset.mainStructure) ...[
            DropdownButtonFormField<StructureFoundationType>(
              initialValue: shape.foundationType,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Foundation'),
              hint: const Text('Select foundation'),
              items: StructureFoundationType.values
                  .map(
                    (type) =>
                        DropdownMenuItem(value: type, child: Text(type.label)),
                  )
                  .toList(),
              onChanged: shapeLocked
                  ? null
                  : (type) {
                      if (type != null) {
                        onShapeFoundationTypeChanged(index, type);
                      }
                    },
            ),
            const SizedBox(height: 10),
          ],
          TextFormField(
            key: ValueKey('shape-$index'),
            initialValue: shape.name,
            decoration: const InputDecoration(labelText: 'Name'),
            enabled: !shapeLocked,
            onChanged: shapeLocked
                ? null
                : (value) => onShapeNameChanged(index, value),
          ),
          const SizedBox(height: 10),
          DropdownButtonFormField<_ShapeFillChoice>(
            initialValue: _fillChoiceForColor(shape.fillColor),
            decoration: const InputDecoration(labelText: 'Fill'),
            items: _ShapeFillChoice.values
                .map(
                  (choice) => DropdownMenuItem(
                    value: choice,
                    child: _ColorChoiceLabel(
                      label: choice.label,
                      color: choice.color,
                    ),
                  ),
                )
                .toList(),
            onChanged: shapeLocked
                ? null
                : (choice) {
                    if (choice != null) {
                      onShapeFillChanged(index, choice.color);
                    }
                  },
          ),
          const SizedBox(height: 10),
          DropdownButtonFormField<_ShapeBorderChoice>(
            initialValue: _borderChoiceForColor(shape.borderColor),
            decoration: const InputDecoration(labelText: 'Border'),
            items: _ShapeBorderChoice.values
                .map(
                  (choice) => DropdownMenuItem(
                    value: choice,
                    child: _ColorChoiceLabel(
                      label: choice.label,
                      color: choice.color,
                    ),
                  ),
                )
                .toList(),
            onChanged: shapeLocked
                ? null
                : (choice) {
                    if (choice != null) {
                      onShapeBorderColorChanged(index, choice.color);
                    }
                  },
          ),
          const SizedBox(height: 10),
          DropdownButtonFormField<double>(
            initialValue: shape.borderWidth,
            decoration: const InputDecoration(labelText: 'Border width'),
            items: const [
              DropdownMenuItem(value: 2.0, child: Text('Thin')),
              DropdownMenuItem(value: 3.0, child: Text('Medium')),
              DropdownMenuItem(value: 5.0, child: Text('Heavy')),
            ],
            onChanged: shapeLocked
                ? null
                : (value) {
                    if (value != null) {
                      onShapeBorderWidthChanged(index, value);
                    }
                  },
          ),
          const SizedBox(height: 10),
          DropdownButtonFormField<GraphShapePattern>(
            initialValue: shape.pattern,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Pattern'),
            items: GraphShapePattern.values
                .map(
                  (pattern) => DropdownMenuItem(
                    value: pattern,
                    child: Text(_patternLabel(pattern)),
                  ),
                )
                .toList(),
            onChanged: shapeLocked
                ? null
                : (pattern) {
                    if (pattern != null) {
                      onShapePatternChanged(index, pattern);
                    }
                  },
          ),
          const SizedBox(height: 10),
          OutlinedButton(
            onPressed: shapeLocked ? null : () => onSetShapeDefault(index),
            child: const Text('Set as Default'),
          ),
          const SizedBox(height: 10),
          _InspectorValue(
            label: 'Linear ft',
            value: MeasurementFormat.linearFeet(
              _shapeLinearFeet(shape),
              includeUnit: false,
            ),
          ),
          const SizedBox(height: 8),
          _InspectorValue(
            label: 'Square ft',
            value: MeasurementFormat.squareFeet(
              _shapeSquareFeet(shape),
              includeUnit: false,
            ),
          ),
        ],
      );
    }

    if (currentSelection.freehandIndex case final index?
        when index < freehandStrokes.length) {
      final stroke = freehandStrokes[index];
      final structureLocked = _isLayerLocked(_GraphLayer.structure);
      return _InspectorSection(
        title: 'Freehand Properties',
        children: [
          DropdownButtonFormField<_MarkerColorChoice>(
            initialValue: _markerColorChoiceForColor(stroke.color),
            decoration: const InputDecoration(labelText: 'Color'),
            items: _MarkerColorChoice.values
                .map(
                  (choice) => DropdownMenuItem(
                    value: choice,
                    child: _ColorChoiceLabel(
                      label: choice.label,
                      color: choice.color,
                    ),
                  ),
                )
                .toList(),
            onChanged: structureLocked
                ? null
                : (choice) {
                    if (choice != null) {
                      onFreehandColorChanged(index, choice.color);
                    }
                  },
          ),
          _LabeledSlider(
            label: 'Width',
            value: stroke.strokeWidth,
            min: 2,
            max: 12,
            enabled: !structureLocked,
            onChanged: (value) => onFreehandWidthChanged(index, value),
          ),
          _LabeledSlider(
            label: 'Opacity',
            value: stroke.opacity,
            min: 0.15,
            max: 1,
            enabled: !structureLocked,
            onChanged: (value) => onFreehandOpacityChanged(index, value),
          ),
          OutlinedButton(
            onPressed:
                structureLocked ? null : () => onSetFreehandDefault(index),
            child: const Text('Set as Default'),
          ),
          const SizedBox(height: 8),
          _InspectorValue(
            label: 'Points',
            value: stroke.points.length.toString(),
          ),
        ],
      );
    }

    return const _InspectorSection(
      title: 'Properties',
      children: [Text('Selected object is no longer available.')],
    );
  }

  _ShapeFillChoice _fillChoiceForColor(Color? color) {
    for (final choice in _ShapeFillChoice.values) {
      if (choice.color == color) {
        return choice;
      }
    }

    return _ShapeFillChoice.none;
  }

  _MarkerColorChoice _markerColorChoiceForColor(Color color) {
    for (final choice in _MarkerColorChoice.values) {
      if (choice.color == color) {
        return choice;
      }
    }

    return _MarkerColorChoice.red;
  }

  _ShapeBorderChoice _borderChoiceForColor(Color color) {
    for (final choice in _ShapeBorderChoice.values) {
      if (choice.color == color) {
        return choice;
      }
    }

    return _ShapeBorderChoice.darkGreen;
  }

  bool _isLayerLocked(_GraphLayer layer) {
    return layerSettings[layer]?.locked ?? false;
  }

  _GraphLayer _layerForAnnotation(GraphAnnotation annotation) {
    return annotation.kind == GraphAnnotationKind.photo
        ? _GraphLayer.photos
        : annotation.kind == GraphAnnotationKind.marker &&
                isTreatmentMarker(annotation.markerType)
            ? _GraphLayer.treatment
            : annotation.kind == GraphAnnotationKind.marker &&
                    utilityMarkerTypes.contains(annotation.markerType)
                ? _GraphLayer.structure
                : _GraphLayer.inspections;
  }

  double _shapeLinearFeet(GraphShape shape) {
    var total = 0.0;

    for (final index in shape.segmentIndexes) {
      if (index >= 0 && index < wallSegments.length) {
        total += wallSegments[index].lengthFeet;
      }
    }

    return total;
  }

  double _shapeSquareFeet(GraphShape shape) {
    if (!shape.closed) return 0;
    return CurveMeasurements.areaPixels([
          for (final index in shape.segmentIndexes)
            if (index >= 0 && index < wallSegments.length) wallSegments[index],
        ]) /
        (WallSegment.pixelsPerFoot * WallSegment.pixelsPerFoot);
  }
}

class _InspectorSection extends StatefulWidget {
  const _InspectorSection({required this.title, required this.children});

  final String title;
  final List<Widget> children;

  @override
  State<_InspectorSection> createState() => _InspectorSectionState();
}

class _InspectorSectionState extends State<_InspectorSection> {
  final _scrollController = ScrollController();

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final showTitle =
        widget.title.isNotEmpty &&
        MediaQuery.sizeOf(context).shortestSide >= 600;
    return Scrollbar(
      controller: _scrollController,
      thumbVisibility: MediaQuery.sizeOf(context).shortestSide < 600,
      child: ListView(
        controller: _scrollController,
        children: [
          if (showTitle)
            Text(
              widget.title,
              style: const TextStyle(fontFamily: 'Bitter', fontSize: 16, height: 1.25, fontWeight: FontWeight.w700),
            ),
          if (showTitle) const SizedBox(height: 12),
          ...widget.children,
        ],
      ),
    );
  }
}
class _InspectorValue extends StatelessWidget {
  const _InspectorValue({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context)
        .textTheme
        .bodySmall
        ?.copyWith(fontFamily: 'Bitter', fontSize: 14, height: 1.3);
    final labelStyle = style?.copyWith(
        color: const Color(0xFF666B62), fontWeight: FontWeight.w600);
    final valueStyle = style?.copyWith(fontWeight: FontWeight.w700);
    return LayoutBuilder(builder: (context, constraints) {
      double width(String text, TextStyle? style) {
        final painter = TextPainter(
            text: TextSpan(text: text, style: style),
            textDirection: Directionality.of(context),
            textScaler: MediaQuery.textScalerOf(context))
          ..layout();
        return painter.width;
      }

      if (width(label, labelStyle) + width(value, valueStyle) + 16 >
          constraints.maxWidth) {
        return Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(label, style: labelStyle),
              const SizedBox(height: 2),
              Text(value, style: valueStyle)
            ]));
      }
      return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(child: Text(label, style: labelStyle)),
        const SizedBox(width: 8),
        Flexible(
            child: Text(value, textAlign: TextAlign.end, style: valueStyle))
      ]);
    });
  }
}

class _ColorChoiceLabel extends StatelessWidget {
  const _ColorChoiceLabel({required this.label, required this.color});

  final String label;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final swatchColor = color ?? Colors.transparent;

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 18,
          height: 18,
          decoration: BoxDecoration(
            color: swatchColor,
            borderRadius: BorderRadius.circular(4),
            border: Border.all(color: const Color(0xFF9B9F96)),
          ),
          child: color == null
              ? const Icon(Icons.block, size: 13, color: Color(0xFF666B62))
              : null,
        ),
        const SizedBox(width: 8),
        Text(label),
      ],
    );
  }
}

/// Marker fill-color field. Restricted to the fixed 8-color marker palette
/// (see [markerColorPalette]) via `flex_color_picker`'s custom-swatch picker
/// - no Material primary/accent/wheel colors are offered here, since markers
/// must only ever use the approved palette. Existing marker colors saved
/// from before this palette existed (i.e. not one of the 8 swatches) are
/// preserved and simply shown with a "Custom" label instead of being reset.
class _MarkerColorPickerField extends StatelessWidget {
  const _MarkerColorPickerField({
    required this.color,
    required this.enabled,
    required this.onColorChanged,
  });

  final Color color;
  final bool enabled;
  final ValueChanged<Color> onColorChanged;

  String get _label {
    for (final entry in markerColorPalette.entries) {
      if (entry.value.toARGB32() == color.toARGB32()) {
        return entry.key;
      }
    }
    return 'Custom';
  }

  Future<void> _openPicker(BuildContext context) async {
    final selected = await showColorPickerDialog(
      context,
      color,
      title: Text(
        'Marker color',
        style: Theme.of(context).textTheme.titleMedium,
      ),
      pickersEnabled: const <ColorPickerType, bool>{
        ColorPickerType.both: false,
        ColorPickerType.primary: false,
        ColorPickerType.accent: false,
        ColorPickerType.bw: false,
        ColorPickerType.custom: true,
        ColorPickerType.wheel: false,
      },
      customColorSwatchesAndNames: markerColorSwatchesAndNames,
      enableShadesSelection: false,
      showColorName: true,
      constraints: const BoxConstraints(
        minHeight: 320,
        minWidth: 300,
        maxWidth: 320,
      ),
    );
    // showColorPickerDialog resolves with the starting color when the
    // dialog is dismissed without a selection. Only report a change when
    // the color actually differs, so opening-then-cancelling this dialog
    // never marks the document dirty (see dirty-state tracking rules).
    if (selected.toARGB32() != color.toARGB32()) {
      onColorChanged(selected);
    }
  }

  @override
  Widget build(BuildContext context) {
    return InputDecorator(
      decoration: const InputDecoration(labelText: 'Color'),
      child: InkWell(
        onTap: enabled ? () => _openPicker(context) : null,
        child: _ColorChoiceLabel(label: _label, color: color),
      ),
    );
  }
}

class _LabeledSlider extends StatelessWidget {
  const _LabeledSlider({
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.enabled,
    required this.onChanged,
  });

  final String label;
  final double value;
  final double min;
  final double max;
  final bool enabled;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '$label ${value.toStringAsFixed(label == 'Rotation' ? 0 : 1)}',
          style: Theme.of(
            context,
          ).textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w700),
        ),
        Slider(
          value: value.clamp(min, max),
          min: min,
          max: max,
          onChanged: enabled ? onChanged : null,
        ),
      ],
    );
  }
}

class _LayersPanel extends StatelessWidget {
  const _LayersPanel({
    required this.wallCount,
    required this.shapeCount,
    required this.inspectionCount,
    required this.treatmentCount,
    required this.photoCount,
    required this.layerSettings,
    required this.traceLayerVisible,
    required this.onToggleVisibility,
    required this.onToggleLock,
  });

  final int wallCount;
  final int shapeCount;
  final int inspectionCount;
  final int treatmentCount;
  final int photoCount;
  final Map<_GraphLayer, _LayerSettings> layerSettings;
  final bool traceLayerVisible;
  final ValueChanged<_GraphLayer> onToggleVisibility;
  final ValueChanged<_GraphLayer> onToggleLock;

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: EdgeInsets.zero,
      children: [
        _LayerRow(
          icon: Icons.foundation_outlined,
          name: 'Building Structure',
          detail: '$wallCount lines • $shapeCount shapes',
          visible: _isVisible(_GraphLayer.structure) &&
              _isVisible(_GraphLayer.shapes),
          locked:
              _isLocked(_GraphLayer.structure) || _isLocked(_GraphLayer.shapes),
          onToggleVisibility: () => onToggleVisibility(_GraphLayer.structure),
          onToggleLock: () => onToggleLock(_GraphLayer.structure),
        ),
        _LayerRow(
          icon: Icons.place_outlined,
          name: 'Inspections',
          detail: '$inspectionCount markers',
          visible: _isVisible(_GraphLayer.inspections),
          locked: _isLocked(_GraphLayer.inspections),
          onToggleVisibility: () => onToggleVisibility(_GraphLayer.inspections),
          onToggleLock: () => onToggleLock(_GraphLayer.inspections),
        ),
        _LayerRow(
          icon: Icons.medical_services_outlined,
          name: 'Treatment',
          detail: '$treatmentCount markers',
          visible: _isVisible(_GraphLayer.treatment),
          locked: _isLocked(_GraphLayer.treatment),
          onToggleVisibility: () => onToggleVisibility(_GraphLayer.treatment),
          onToggleLock: () => onToggleLock(_GraphLayer.treatment),
        ),
        _LayerRow(
          icon: Icons.photo_camera_outlined,
          name: 'Photos',
          detail: '$photoCount pins',
          visible: _isVisible(_GraphLayer.photos),
          locked: _isLocked(_GraphLayer.photos),
          onToggleVisibility: () => onToggleVisibility(_GraphLayer.photos),
          onToggleLock: () => onToggleLock(_GraphLayer.photos),
        ),
        _LayerRow(
          icon: Icons.layers_outlined,
          name: 'Trace Layer',
          detail: traceLayerVisible ? 'address trace visible' : 'hidden',
          visible: traceLayerVisible,
          locked: _isLocked(_GraphLayer.trace),
          onToggleVisibility: () => onToggleVisibility(_GraphLayer.trace),
          onToggleLock: () => onToggleLock(_GraphLayer.trace),
        ),
      ],
    );
  }

  bool _isVisible(_GraphLayer layer) {
    if (layer == _GraphLayer.trace) {
      return traceLayerVisible;
    }

    return layerSettings[layer]?.visible ?? true;
  }

  bool _isLocked(_GraphLayer layer) {
    return layerSettings[layer]?.locked ?? false;
  }
}

class _LayerRow extends StatelessWidget {
  const _LayerRow({
    required this.icon,
    required this.name,
    required this.detail,
    required this.visible,
    required this.locked,
    required this.onToggleVisibility,
    required this.onToggleLock,
  });

  final IconData icon;
  final String name;
  final String detail;
  final bool visible;
  final bool locked;
  final VoidCallback onToggleVisibility;
  final VoidCallback onToggleLock;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Icon(icon, size: 18, color: Theme.of(context).colorScheme.primary),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(
                    context,
                  ).textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w700),
                ),
                Text(
                  detail,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: const Color(0xFF666B62),
                      ),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: visible ? 'Hide layer' : 'Show layer',
            visualDensity: VisualDensity.compact,
            onPressed: onToggleVisibility,
            icon: Icon(
              visible
                  ? Icons.visibility_outlined
                  : Icons.visibility_off_outlined,
              size: 17,
            ),
          ),
          IconButton(
            tooltip: locked ? 'Unlock layer' : 'Lock layer',
            visualDensity: VisualDensity.compact,
            onPressed: onToggleLock,
            icon: Icon(
              locked ? Icons.lock_outline : Icons.lock_open_outlined,
              size: 17,
            ),
          ),
        ],
      ),
    );
  }
}

class _CanvasSurface extends StatelessWidget {
  const _CanvasSurface({
    this.beforeGraph,
    this.paintToken,
    this.labels = const LabelPresentation(),
    this.drawingScale = const DrawingScale(),
    required this.canvasSize,
    required this.sceneBounds,
    required this.wallSegments,
    required this.annotations,
    required this.shapes,
    required this.freehandStrokes,
    required this.traces,
    required this.draftFreehandPoints,
    required this.previewShapeSegments,
    required this.previewShape,
    required this.hiddenSegmentIndexes,
    required this.gridVisible,
    required this.selectedSegmentIndex,
    required this.selectedAnnotationIndex,
    required this.selectedShapeIndex,
    required this.selectedFreehandIndex,
    required this.selectedTraceIndex,
    required this.hoveredSegmentIndex,
    required this.hoveredAnnotationIndex,
    required this.hoveredShapeIndex,
    required this.hoveredFreehandIndex,
    required this.hoveredTraceIndex,
    required this.activeWallStart,
    required this.previewSegment,
    required this.treatmentCalloutTip,
    required this.treatmentCalloutBox,
    required this.activeCalloutKind,
    required this.structureVisible,
    required this.shapesVisible,
    required this.inspectionsVisible,
    required this.treatmentVisible,
    required this.photosVisible,
    required this.traceLayerVisible,
  });

  final void Function(Canvas, Size)? beforeGraph;
  final Object? paintToken;
  final Size canvasSize;
  final DrawingScale drawingScale;
  final LabelPresentation labels;
  final Rect sceneBounds;
  final List<WallSegment> wallSegments;
  final List<GraphAnnotation> annotations;
  final List<GraphShape> shapes;
  final List<FreehandStroke> freehandStrokes;
  final List<TraceGeometry> traces;
  final List<GraphPoint> draftFreehandPoints;
  final List<WallSegment> previewShapeSegments;
  final GraphShape? previewShape;
  final Set<int> hiddenSegmentIndexes;
  final bool gridVisible;
  final int? selectedSegmentIndex;
  final int? selectedAnnotationIndex;
  final int? selectedShapeIndex;
  final int? selectedFreehandIndex;
  final int? selectedTraceIndex;
  final int? hoveredSegmentIndex;
  final int? hoveredAnnotationIndex;
  final int? hoveredShapeIndex;
  final int? hoveredFreehandIndex;
  final int? hoveredTraceIndex;
  final GraphPoint? activeWallStart;
  final WallSegment? previewSegment;
  final GraphPoint? treatmentCalloutTip;
  final Offset? treatmentCalloutBox;
  final _CalloutKind? activeCalloutKind;
  final bool structureVisible;
  final bool shapesVisible;
  final bool inspectionsVisible;
  final bool treatmentVisible;
  final bool photosVisible;
  final bool traceLayerVisible;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: canvasSize.width,
      height: canvasSize.height,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          CustomPaint(
            key: const ValueKey('graph-canvas-paint'),
            size: canvasSize,
            painter: GraphGridPainter(
              visible: gridVisible,
              sceneBounds: sceneBounds,
              drawingScale: drawingScale,
            ),
            foregroundPainter: _GraphOverlayPainter(
              beforeGraph: beforeGraph,
              paintToken: paintToken,
              labels: labels,
              sceneBounds: sceneBounds,
              wallSegments: wallSegments,
              annotations: annotations,
              shapes: shapes,
              freehandStrokes: freehandStrokes,
              draftFreehandPoints: draftFreehandPoints,
              previewShapeSegments: previewShapeSegments,
              previewShape: previewShape,
              hiddenSegmentIndexes: hiddenSegmentIndexes,
              selectedSegmentIndex: selectedSegmentIndex,
              selectedAnnotationIndex: selectedAnnotationIndex,
              selectedShapeIndex: selectedShapeIndex,
              selectedFreehandIndex: selectedFreehandIndex,
              hoveredSegmentIndex: hoveredSegmentIndex,
              hoveredAnnotationIndex: hoveredAnnotationIndex,
              hoveredShapeIndex: hoveredShapeIndex,
              hoveredFreehandIndex: hoveredFreehandIndex,
              activeWallStart: activeWallStart,
              previewSegment: previewSegment,
              treatmentCalloutTip: treatmentCalloutTip,
              treatmentCalloutBox: treatmentCalloutBox,
              activeCalloutKind: activeCalloutKind,
              structureVisible: structureVisible,
              shapesVisible: shapesVisible,
              inspectionsVisible: inspectionsVisible,
              treatmentVisible: treatmentVisible,
              photosVisible: photosVisible,
            ),
            child: SizedBox(
              width: canvasSize.width,
              height: canvasSize.height,
              child: traceLayerVisible
                  ? _TraceLayer(
                      labels: labels,
                      showDetails: !labels.bounded || MediaQuery.sizeOf(context).shortestSide >= 600,
                      showSummary: !labels.bounded,
                      traces: traces,
                      selectedTraceIndex: selectedTraceIndex,
                      hoveredTraceIndex: hoveredTraceIndex,
                    )
                  : null,
            ),
          ),
        ],
      ),
    );
  }
}

class _GraphOverlayPainter extends CustomPainter {
  final void Function(Canvas, Size)? beforeGraph;
  final Object? paintToken;
  final LabelPresentation labels;
  final bool screenMarkerMinimum;
  final Rect sceneBounds;
  const _GraphOverlayPainter({
    this.beforeGraph,
    this.paintToken,
    this.labels = const LabelPresentation(),
    this.screenMarkerMinimum = true,
    required this.sceneBounds,
    required this.wallSegments,
    required this.annotations,
    required this.shapes,
    required this.freehandStrokes,
    required this.draftFreehandPoints,
    required this.previewShapeSegments,
    required this.previewShape,
    required this.hiddenSegmentIndexes,
    required this.selectedSegmentIndex,
    required this.selectedAnnotationIndex,
    required this.selectedShapeIndex,
    required this.selectedFreehandIndex,
    required this.hoveredSegmentIndex,
    required this.hoveredAnnotationIndex,
    required this.hoveredShapeIndex,
    required this.hoveredFreehandIndex,
    required this.activeWallStart,
    required this.previewSegment,
    required this.treatmentCalloutTip,
    required this.treatmentCalloutBox,
    required this.activeCalloutKind,
    required this.structureVisible,
    required this.shapesVisible,
    required this.inspectionsVisible,
    required this.treatmentVisible,
    required this.photosVisible,
  });

  final List<WallSegment> wallSegments;
  final List<GraphAnnotation> annotations;
  final List<GraphShape> shapes;
  final List<FreehandStroke> freehandStrokes;
  final List<GraphPoint> draftFreehandPoints;
  final List<WallSegment> previewShapeSegments;
  final GraphShape? previewShape;
  final Set<int> hiddenSegmentIndexes;
  final int? selectedSegmentIndex;
  final int? selectedAnnotationIndex;
  final int? selectedShapeIndex;
  final int? selectedFreehandIndex;
  final int? hoveredSegmentIndex;
  final int? hoveredAnnotationIndex;
  final int? hoveredShapeIndex;
  final int? hoveredFreehandIndex;
  final GraphPoint? activeWallStart;
  final WallSegment? previewSegment;
  final GraphPoint? treatmentCalloutTip;
  final Offset? treatmentCalloutBox;
  final _CalloutKind? activeCalloutKind;
  final bool structureVisible;
  final bool shapesVisible;
  final bool inspectionsVisible;
  final bool treatmentVisible;
  final bool photosVisible;

  @override
  void paint(Canvas canvas, Size size) {
    beforeGraph?.call(canvas, size);
    if (shapesVisible) {
      GraphShapesPainter(
        labels: labels,
        shapes: shapes,
        segments: wallSegments,
        selectedShapeIndex: selectedShapeIndex,
        hoveredShapeIndex: hoveredShapeIndex,
        structureVisible: shapesVisible,
        treatmentVisible: treatmentVisible,
      ).paint(canvas, size);
    }
    if (structureVisible) {
      WallSegmentsPainter(
        labels: labels,
        segments: wallSegments,
        selectedSegmentIndex: selectedSegmentIndex,
        hoveredSegmentIndex: hoveredSegmentIndex,
        activeWallStart: activeWallStart,
        previewSegment: previewSegment,
        hiddenSegmentIndexes: hiddenSegmentIndexes,
      ).paint(canvas, size);
      final shapePreview = previewShape;
      if (shapePreview != null && previewShapeSegments.isNotEmpty) {
        GraphShapesPainter(
          labels: labels,
          shapes: [shapePreview],
          segments: previewShapeSegments,
          selectedShapeIndex: null,
          hoveredShapeIndex: null,
        ).paint(canvas, size);
      }
      FreehandStrokesPainter(
        strokes: freehandStrokes,
        draftPoints: draftFreehandPoints,
        selectedStrokeIndex: selectedFreehandIndex,
        hoveredStrokeIndex: hoveredFreehandIndex,
      ).paint(canvas, size);
    }
    final calloutKind = activeCalloutKind;
    final previewAnnotations = treatmentCalloutTip == null ||
            treatmentCalloutBox == null ||
            calloutKind == null
        ? annotations
        : [
            ...annotations,
            GraphAnnotation(
              kind: calloutKind == _CalloutKind.treatment
                  ? GraphAnnotationKind.marker
                  : GraphAnnotationKind.text,
              point: GraphPoint.fromOffset(treatmentCalloutBox!),
              label: calloutKind == _CalloutKind.treatment
                  ? 'Treatment Note'
                  : 'Callout Box',
              markerType: calloutKind == _CalloutKind.treatment
                  ? GraphMarkerType.treatmentNote
                  : GraphMarkerType.damage,
              textColor: calloutKind == _CalloutKind.treatment
                  ? Colors.black
                  : const Color(0xFFCC2000),
              backgroundColor: calloutKind == _CalloutKind.treatment
                  ? const Color(0xFF245BDB)
                  : const Color(0xFFFFEB00),
              borderColor: Colors.black,
              extraProperties: {
                'calloutTipX': treatmentCalloutTip!.x,
                'calloutTipY': treatmentCalloutTip!.y,
              },
            ),
          ];
    GraphAnnotationsPainter(
      labels: labels,
      screenMarkerMinimum: screenMarkerMinimum,
      sceneBounds: sceneBounds,
      annotations: previewAnnotations,
      selectedAnnotationIndex: selectedAnnotationIndex,
      hoveredAnnotationIndex: hoveredAnnotationIndex,
      inspectionsVisible: inspectionsVisible,
      treatmentVisible: treatmentVisible,
      structureVisible: structureVisible,
      photosVisible: photosVisible,
    ).paint(canvas, size);
  }

  @override
  bool shouldRepaint(covariant _GraphOverlayPainter oldDelegate) {
    return oldDelegate.paintToken != paintToken ||
        oldDelegate.beforeGraph != beforeGraph ||
        oldDelegate.labels.zoom != labels.zoom ||
        oldDelegate.labels.textScale != labels.textScale ||
        oldDelegate.sceneBounds != sceneBounds ||
        oldDelegate.wallSegments != wallSegments ||
        oldDelegate.annotations != annotations ||
        oldDelegate.shapes != shapes ||
        oldDelegate.freehandStrokes != freehandStrokes ||
        oldDelegate.draftFreehandPoints != draftFreehandPoints ||
        oldDelegate.previewShapeSegments != previewShapeSegments ||
        oldDelegate.previewShape != previewShape ||
        oldDelegate.hiddenSegmentIndexes != hiddenSegmentIndexes ||
        oldDelegate.selectedSegmentIndex != selectedSegmentIndex ||
        oldDelegate.selectedAnnotationIndex != selectedAnnotationIndex ||
        oldDelegate.selectedShapeIndex != selectedShapeIndex ||
        oldDelegate.selectedFreehandIndex != selectedFreehandIndex ||
        oldDelegate.hoveredSegmentIndex != hoveredSegmentIndex ||
        oldDelegate.hoveredAnnotationIndex != hoveredAnnotationIndex ||
        oldDelegate.hoveredShapeIndex != hoveredShapeIndex ||
        oldDelegate.hoveredFreehandIndex != hoveredFreehandIndex ||
        oldDelegate.activeWallStart != activeWallStart ||
        oldDelegate.previewSegment != previewSegment ||
        oldDelegate.treatmentCalloutTip != treatmentCalloutTip ||
        oldDelegate.treatmentCalloutBox != treatmentCalloutBox ||
        oldDelegate.activeCalloutKind != activeCalloutKind ||
        oldDelegate.structureVisible != structureVisible ||
        oldDelegate.shapesVisible != shapesVisible ||
        oldDelegate.inspectionsVisible != inspectionsVisible ||
        oldDelegate.treatmentVisible != treatmentVisible ||
        oldDelegate.photosVisible != photosVisible;
  }
}

class _TraceLayer extends StatefulWidget {
  final LabelPresentation labels;
  const _TraceLayer({
    required this.labels,
    required this.showDetails,
    this.showSummary = true,
    required this.traces,
    required this.selectedTraceIndex,
    required this.hoveredTraceIndex,
  });

  final List<TraceGeometry> traces;
  final bool showDetails;
  final bool showSummary;
  final int? selectedTraceIndex;
  final int? hoveredTraceIndex;

  @override
  State<_TraceLayer> createState() => _TraceLayerState();
}

class _TraceLayerState extends State<_TraceLayer> {
  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant _TraceLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    _load();
  }

  void _load() {
    TraceImageryCache.instance.retain(this, widget.traces);
    for (final trace in widget.traces) {
      if (trace.imagery != null) {
        unawaited(
          TraceImageryCache.instance.load(trace.imagery!).catchError((
            Object error,
          ) {
            debugPrint('Trace imagery decode failed: $error');
          }),
        );
      }
    }
  }

  @override
  void dispose() {
    TraceImageryCache.instance.release(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
        child: CustomPaint(
          size: const Size(double.infinity, double.infinity),
          painter: TraceGeometryPainter(
            labels: widget.labels,
            showDetails: widget.showDetails,
            showSummary: widget.showSummary,
            traces: widget.traces,
            selectedTraceIndex: widget.selectedTraceIndex,
            hoveredTraceIndex: widget.hoveredTraceIndex,
          ),
        ),
      );
}

enum _UndoKind {
  snapshot,
  wallStart,
  wallSegment,
  annotation,
  freehand,
  textEdit,
  move,
  shapeFinish,
}

enum _SelectionKind { annotation, segment, shape, freehand, trace }

enum _ContextAction {
  copy,
  paste,
  duplicate,
  delete,
  bringForward,
  sendBackward,
  bringToFront,
  sendToBack,
  group,
  ungroup,
  lock,
  unlock,
  properties,
}

enum _ReorderDirection { forward, backward, front, back }

class _ClipboardItem {
  const _ClipboardItem(this.selection);

  final _Selection selection;
}

enum _GraphLayer { structure, shapes, inspections, treatment, photos, trace }

class _LayerSettings {
  const _LayerSettings({this.visible = true, this.locked = false});

  final bool visible;
  final bool locked;

  _LayerSettings copyWith({bool? visible, bool? locked}) {
    return _LayerSettings(
      visible: visible ?? this.visible,
      locked: locked ?? this.locked,
    );
  }
}

class _MarkerStyleDefaults {
  const _MarkerStyleDefaults({required this.color, required this.size});

  factory _MarkerStyleDefaults.fromMarkerType(GraphMarkerType markerType) {
    return _MarkerStyleDefaults(
      color: markerType.defaultColor,
      size: utilityMarkerTypes.contains(markerType) ? 1.0 : 1.2,
    );
  }

  final Color color;
  final double size;
}

class _DrawingStyleDefaults {
  const _DrawingStyleDefaults({
    required this.fillColor,
    required this.fillOpacity,
    required this.borderColor,
    required this.borderWidth,
    required this.pattern,
    required this.lineColor,
    required this.lineWidth,
    required this.linePattern,
  });

  factory _DrawingStyleDefaults.fromPreset(GraphDrawingPreset preset) {
    return _DrawingStyleDefaults(
      fillColor: preset.defaultFillColor,
      fillOpacity: preset.defaultFillOpacity,
      borderColor: preset.defaultBorderColor,
      borderWidth: preset.defaultBorderWidth,
      pattern: preset.defaultPattern,
      lineColor: preset.defaultLineColor,
      lineWidth: preset.defaultLineWidth,
      linePattern: _linePatternFromPresetValue(preset.defaultLinePattern),
    );
  }

  final Color? fillColor;
  final double fillOpacity;
  final Color borderColor;
  final double borderWidth;
  final GraphShapePattern pattern;
  final Color lineColor;
  final double lineWidth;
  final LinePattern linePattern;

  _DrawingStyleDefaults copyWith({
    Color? fillColor,
    bool clearFillColor = false,
    double? fillOpacity,
    Color? borderColor,
    double? borderWidth,
    GraphShapePattern? pattern,
    Color? lineColor,
    double? lineWidth,
    LinePattern? linePattern,
  }) {
    return _DrawingStyleDefaults(
      fillColor: clearFillColor ? null : fillColor ?? this.fillColor,
      fillOpacity: fillOpacity ?? this.fillOpacity,
      borderColor: borderColor ?? this.borderColor,
      borderWidth: borderWidth ?? this.borderWidth,
      pattern: pattern ?? this.pattern,
      lineColor: lineColor ?? this.lineColor,
      lineWidth: lineWidth ?? this.lineWidth,
      linePattern: linePattern ?? this.linePattern,
    );
  }
}

LinePattern _linePatternFromPresetValue(LinePatternValue value) {
  return switch (value) {
    LinePatternValue.solid => LinePattern.solid,
    LinePatternValue.dashed => LinePattern.dashed,
    LinePatternValue.xMarks => LinePattern.xMarks,
    LinePatternValue.dottedSmall => LinePattern.dottedSmall,
    LinePatternValue.dottedLarge => LinePattern.dottedLarge,
    LinePatternValue.diamonds => LinePattern.diamonds,
  };
}

class _Selection {
  const _Selection._({required this.kind, required this.index});

  factory _Selection.annotation(int index) {
    return _Selection._(kind: _SelectionKind.annotation, index: index);
  }

  factory _Selection.segment(int index) {
    return _Selection._(kind: _SelectionKind.segment, index: index);
  }

  factory _Selection.shape(int index) {
    return _Selection._(kind: _SelectionKind.shape, index: index);
  }

  factory _Selection.freehand(int index) {
    return _Selection._(kind: _SelectionKind.freehand, index: index);
  }

  factory _Selection.trace(int index) {
    return _Selection._(kind: _SelectionKind.trace, index: index);
  }

  final _SelectionKind kind;
  final int index;

  int? get annotationIndex => kind == _SelectionKind.annotation ? index : null;

  int? get segmentIndex => kind == _SelectionKind.segment ? index : null;

  int? get shapeIndex => kind == _SelectionKind.shape ? index : null;

  int? get freehandIndex => kind == _SelectionKind.freehand ? index : null;

  int? get traceIndex => kind == _SelectionKind.trace ? index : null;

  @override
  bool operator ==(Object other) =>
      other is _Selection && other.kind == kind && other.index == index;

  @override
  int get hashCode => Object.hash(kind, index);
}

class _EditorSnapshot {
  const _EditorSnapshot({
    required this.serializationState,
    required this.wallSegments,
    required this.annotations,
    required this.shapes,
    required this.freehandStrokes,
    required this.traces,
    required this.measurementCalibration,
    required this.activeWallStart,
    required this.activePathStartPoint,
    required this.pendingCurveControlPoint,
    required this.activePathStartSegmentIndex,
  });

  factory _EditorSnapshot.capture(_GraphCanvasScreenState state) =>
      _EditorSnapshot(
        serializationState: state._document.serializationState,
        wallSegments: List<WallSegment>.of(state._wallSegments),
        annotations: List<GraphAnnotation>.of(state._annotations),
        shapes: List<GraphShape>.of(state._shapes),
        freehandStrokes: List<FreehandStroke>.of(state._freehandStrokes),
        traces: List<TraceGeometry>.of(state._traces),
        measurementCalibration: state._document.measurementCalibration,
        activeWallStart: state._activeWallStart,
        activePathStartPoint: state._activePathStartPoint,
        pendingCurveControlPoint: state._pendingCurveControlPoint,
        activePathStartSegmentIndex: state._activePathStartSegmentIndex,
      );

  final Map<String, Object?> serializationState;
  final List<WallSegment> wallSegments;
  final List<GraphAnnotation> annotations;
  final List<GraphShape> shapes;
  final List<FreehandStroke> freehandStrokes;
  final List<TraceGeometry> traces;
  final MeasurementCalibration measurementCalibration;
  final GraphPoint? activeWallStart;
  final GraphPoint? activePathStartPoint;
  final GraphPoint? pendingCurveControlPoint;
  final int? activePathStartSegmentIndex;

  void restore(_GraphCanvasScreenState state) {
    state._clearObjectInteraction();
    state._wallSegments = wallSegments;
    state._annotations = annotations;
    state._shapes = shapes;
    state._freehandStrokes = freehandStrokes;
    state._document.replaceTraces(traces);
    state._document.setMeasurementCalibration(measurementCalibration);
    state._document.restoreSerializationState(serializationState);
    state._activeWallStart = activeWallStart;
    state._activePathStartPoint = activePathStartPoint;
    state._pendingCurveControlPoint = pendingCurveControlPoint;
    state._activePathStartSegmentIndex = activePathStartSegmentIndex;
    state._previewSegment = null;
  }
}

class _RedoEntry {
  const _RedoEntry({required this.snapshot, required this.undoEntry});

  final _EditorSnapshot snapshot;
  final _UndoEntry undoEntry;
}

class _UndoEntry {
  const _UndoEntry(
    this.kind, {
    this.previousSnapshot,
    this.annotationIndex,
    this.previousAnnotation,
    this.previousWallSegments,
    this.previousAnnotations,
    this.previousShapes,
    this.previousFreehandStrokes,
    this.previousTraces,
    this.previousActiveWallStart,
    this.previousActivePathStartPoint,
    this.previousActivePathStartSegmentIndex,
    this.shapeIndex,
    this.addedSegmentCount = 0,
  });

  final _UndoKind kind;
  final _EditorSnapshot? previousSnapshot;
  final int? annotationIndex;
  final GraphAnnotation? previousAnnotation;
  final List<WallSegment>? previousWallSegments;
  final List<GraphAnnotation>? previousAnnotations;
  final List<GraphShape>? previousShapes;
  final List<FreehandStroke>? previousFreehandStrokes;
  final List<TraceGeometry>? previousTraces;
  final GraphPoint? previousActiveWallStart;
  final GraphPoint? previousActivePathStartPoint;
  final int? previousActivePathStartSegmentIndex;
  final int? shapeIndex;
  final int addedSegmentCount;
}

enum _CanvasMessageSeverity { info, success, warning, error }

enum _SidePanelMode { properties, layers }

enum _CalloutKind { annotation, treatment }

enum _PhotoSource { files, camera }

// Item 10 of the production pass: the user's choice when a Save would
// otherwise silently overwrite a graph already saved to Holloman Ops
// Brain.
enum _SaveConflictChoice { overwrite, saveAsNew, cancel }

enum _DeviceCopy { missing, unchanged, changed }

enum _EditorFileAction {
  editGraphInformation,
  saveGraphFile,
  exportPdf,
  exportPng,
  savePng,
  savePdf,
  emailPdf,
  saveAndCreateSalesBrainReport,
  newWithExistingStructure,
}

enum _EditorOptionAction {
  resetQuickTools,
  layers,
  deleteSelection,
  chooseOverlap,
  changeShapeType,
  scale1,
  scale2,
  scale3,
  scale4,
  scale10,
  smallerLabels,
  largerLabels,
  clearGraph,
  resetZoom,
  fitDrawing,
  grid,
  snapGrid,
}

enum _DragKind {
  calloutTip,
  calloutResize,
  wallEndpoint,
  segment,
  annotation,
  shape,
  shapeResize,
  shapeRotation,
  freehand,
  traceVertex,
  traceMove,
  traceRotation,
}

class _DragTarget {
  const _DragTarget._({
    required this.kind,
    required this.distance,
    this.annotationIndex,
    this.segmentIndex,
    this.shapeIndex,
    this.freehandIndex,
    this.traceIndex,
    this.traceVertexIndex,
    this.traceCenter,
    this.endpointRefs = const <_SegmentEndpointRef>[],
    this.movesActiveWallStart = false,
    this.movesActivePathStart = false,
    this.originalPoint,
    this.shapeCenter,
    this.originalBounds,
    this.resizeHandleIndex = 0,
    this.initialAngleRadians = 0,
    this.originalRotationDegrees = 0,
    this.selection,
  });

  factory _DragTarget.annotation({
    required int annotationIndex,
    required double distance,
    GraphPoint? originalPoint,
  }) {
    return _DragTarget._(
      kind: _DragKind.annotation,
      annotationIndex: annotationIndex,
      distance: distance,
      originalPoint: originalPoint,
      selection: _Selection.annotation(annotationIndex),
    );
  }

  factory _DragTarget.segment({
    required int segmentIndex,
    required double distance,
    required GraphPoint originalPoint,
  }) {
    return _DragTarget._(
      kind: _DragKind.segment,
      segmentIndex: segmentIndex,
      distance: distance,
      originalPoint: originalPoint,
      selection: _Selection.segment(segmentIndex),
    );
  }

  factory _DragTarget.wallEndpoint({
    required List<_SegmentEndpointRef> endpointRefs,
    required bool movesActiveWallStart,
    required bool movesActivePathStart,
    required GraphPoint originalPoint,
    required double distance,
  }) {
    return _DragTarget._(
      kind: _DragKind.wallEndpoint,
      endpointRefs: endpointRefs,
      movesActiveWallStart: movesActiveWallStart,
      movesActivePathStart: movesActivePathStart,
      originalPoint: originalPoint,
      distance: distance,
      selection: endpointRefs.isEmpty
          ? null
          : _Selection.segment(endpointRefs.first.segmentIndex),
    );
  }

  factory _DragTarget.shape({
    required int shapeIndex,
    required double distance,
    required GraphPoint originalPoint,
  }) {
    return _DragTarget._(
      kind: _DragKind.shape,
      shapeIndex: shapeIndex,
      distance: distance,
      originalPoint: originalPoint,
      selection: _Selection.shape(shapeIndex),
    );
  }

  factory _DragTarget.shapeResize({
    required int shapeIndex,
    required double distance,
    required GraphPoint originalPoint,
    required Rect originalBounds,
    required int resizeHandleIndex,
  }) {
    return _DragTarget._(
      kind: _DragKind.shapeResize,
      shapeIndex: shapeIndex,
      distance: distance,
      originalPoint: originalPoint,
      originalBounds: originalBounds,
      resizeHandleIndex: resizeHandleIndex,
      selection: _Selection.shape(shapeIndex),
    );
  }

  factory _DragTarget.shapeRotation({
    required int shapeIndex,
    required double distance,
    required GraphPoint originalPoint,
    required GraphPoint shapeCenter,
    required double initialAngleRadians,
    required double originalRotationDegrees,
  }) {
    return _DragTarget._(
      kind: _DragKind.shapeRotation,
      shapeIndex: shapeIndex,
      distance: distance,
      originalPoint: originalPoint,
      shapeCenter: shapeCenter,
      initialAngleRadians: initialAngleRadians,
      originalRotationDegrees: originalRotationDegrees,
      selection: _Selection.shape(shapeIndex),
    );
  }

  factory _DragTarget.freehand({
    required int freehandIndex,
    required double distance,
    required GraphPoint originalPoint,
  }) {
    return _DragTarget._(
      kind: _DragKind.freehand,
      freehandIndex: freehandIndex,
      distance: distance,
      originalPoint: originalPoint,
      selection: _Selection.freehand(freehandIndex),
    );
  }

  factory _DragTarget.traceVertex({
    required int traceIndex,
    required int traceVertexIndex,
    required GraphPoint originalPoint,
    required double distance,
  }) {
    return _DragTarget._(
      kind: _DragKind.traceVertex,
      traceIndex: traceIndex,
      traceVertexIndex: traceVertexIndex,
      originalPoint: originalPoint,
      distance: distance,
      selection: _Selection.trace(traceIndex),
    );
  }

  factory _DragTarget.traceMove({
    required int traceIndex,
    required GraphPoint originalPoint,
  }) {
    return _DragTarget._(
      kind: _DragKind.traceMove,
      traceIndex: traceIndex,
      distance: 0,
      originalPoint: originalPoint,
      selection: _Selection.trace(traceIndex),
    );
  }

  factory _DragTarget.traceRotation({
    required int traceIndex,
    required double distance,
    required GraphPoint originalPoint,
    required GraphPoint traceCenter,
    required double initialAngleRadians,
  }) {
    return _DragTarget._(
      kind: _DragKind.traceRotation,
      traceIndex: traceIndex,
      distance: distance,
      originalPoint: originalPoint,
      traceCenter: traceCenter,
      initialAngleRadians: initialAngleRadians,
      selection: _Selection.trace(traceIndex),
    );
  }

  final _DragKind kind;
  final double distance;
  final int? annotationIndex;
  final int? segmentIndex;
  final int? shapeIndex;
  final int? freehandIndex;
  final int? traceIndex;
  final int? traceVertexIndex;
  final GraphPoint? traceCenter;
  final List<_SegmentEndpointRef> endpointRefs;
  final bool movesActiveWallStart;
  final bool movesActivePathStart;
  final GraphPoint? originalPoint;
  final GraphPoint? shapeCenter;
  final Rect? originalBounds;
  final int resizeHandleIndex;
  final double initialAngleRadians;
  final double originalRotationDegrees;
  final _Selection? selection;
}

class _SegmentEndpointRef {
  const _SegmentEndpointRef({
    required this.segmentIndex,
    required this.isStart,
  });

  final int segmentIndex;
  final bool isStart;
}

class _TextLabelDialog extends StatefulWidget {
  const _TextLabelDialog({
    this.numeric = false,
    required this.title,
    required this.initialText,
  });

  final String title;
  final bool numeric;
  final String initialText;

  @override
  State<_TextLabelDialog> createState() => _TextLabelDialogState();
}

class _TextLabelDialogState extends State<_TextLabelDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialText);
    if (widget.numeric) {
      _controller.selection = TextSelection(
        baseOffset: 0,
        extentOffset: widget.initialText.length,
      );
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _save() {
    Navigator.of(context).pop(_controller.text.trim());
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        controller: _controller,
        keyboardType: widget.numeric
            ? const TextInputType.numberWithOptions(decimal: true)
            : TextInputType.text,
        inputFormatters: widget.numeric
            ? [FilteringTextInputFormatter.allow(RegExp(r'[0-9.]'))]
            : null,
        autofocus: true,
        decoration: InputDecoration(
          labelText: widget.numeric ? 'Moisture %' : 'Label',
          border: const OutlineInputBorder(),
        ),
        textInputAction: TextInputAction.done,
        onSubmitted: (_) => _save(),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _save, child: const Text('Save')),
      ],
    );
  }
}

class _FinishShapeResult {
  const _FinishShapeResult({
    required this.name,
    required this.closeShape,
    required this.fillColor,
    required this.fillOpacity,
    required this.borderColor,
    required this.borderWidth,
    required this.pattern,
  });

  final String name;
  final bool closeShape;
  final Color? fillColor;
  final double fillOpacity;
  final Color borderColor;
  final double borderWidth;
  final GraphShapePattern pattern;
}

enum _ShapeFillChoice {
  none('None', null, 0),
  noteYellow('Note yellow', Color(0xFFFFF2B8), 0.85),
  lime('Lime', Color(0xFFB6D94C), 0.34),
  teal('Teal', Color(0xFF24A69A), 0.32),
  blue('Blue', Color(0xFF3D7CFF), 0.30),
  violet('Violet', Color(0xFF8E5CF7), 0.30),
  amber('Amber', Color(0xFFFFB52E), 0.36),
  red('Red', Color(0xFFFF5A47), 0.30);

  const _ShapeFillChoice(this.label, this.color, this.opacity);

  final String label;
  final Color? color;
  final double opacity;
}

enum _ShapeBorderChoice {
  darkGreen('Dark green', Color(0xFF214D38)),
  black('Black', Color(0xFF1C2B22)),
  blue('Blue', Color(0xFF245BDB)),
  violet('Violet', Color(0xFF7048D8)),
  orange('Orange', Color(0xFFD1721E)),
  red('Red', Color(0xFFD33A2C));

  const _ShapeBorderChoice(this.label, this.color);

  final String label;
  final Color color;
}

enum _MarkerColorChoice {
  red('Red', Color(0xFFD33A2C)),
  orange('Orange', Color(0xFFE5792A)),
  yellow('Yellow', Color(0xFFE0AD19)),
  green('Green', Color(0xFF2E7D55)),
  teal('Teal', Color(0xFF168AAD)),
  blue('Blue', Color(0xFF245BDB)),
  purple('Purple', Color(0xFF7048D8)),
  black('Black', Color(0xFF1C2B22));

  const _MarkerColorChoice(this.label, this.color);

  final String label;
  final Color color;
}

String _patternLabel(GraphShapePattern pattern) {
  return switch (pattern) {
    GraphShapePattern.none => 'None',
    GraphShapePattern.diagonal => 'Diagonal',
    GraphShapePattern.reverseDiagonal => 'Reverse diagonal',
    GraphShapePattern.crossHatch => 'Cross hatch',
    GraphShapePattern.horizontal => 'Horizontal',
    GraphShapePattern.vertical => 'Vertical',
    GraphShapePattern.grid => 'Grid',
    GraphShapePattern.dots => 'Dots',
    GraphShapePattern.largeDots => 'Large dots',
    GraphShapePattern.checker => 'Checker',
    GraphShapePattern.blockwork => 'Blockwork (PAT)',
    GraphShapePattern.brick => 'Brick (PAT)',
    GraphShapePattern.checkerplate => 'Checkerplate (PAT)',
  };
}
