import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:digifarmer/constants/constants.dart';
import 'package:digifarmer/provider/detection_provider.dart';
import 'package:digifarmer/widgets/animation.dart';
import 'package:digifarmer/widgets/detect_button.dart';
import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_tflite/flutter_tflite.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';
import 'package:remixicon/remixicon.dart';

class DetectPage extends StatefulWidget {
  const DetectPage({
    super.key,
    required this.title,
    required this.imagePath,
    required this.color,
  });

  final String title;
  final String color;
  final String imagePath;

  @override
  State<DetectPage> createState() => _DetectPageState();
}

class _DetectPageState extends State<DetectPage> {
  File? _imageFile;

  bool _isModelReady = false;
  bool _isDetecting = false;
  bool _isPickingImage = false;
  bool _isLoadingModel = true;

  String? _modelError;

  // ---------------- STRICT VALIDATION SETTINGS ----------------
  // Top prediction must be at least this confident.
  static const double minimumConfidence = 0.90;

  // Gap between 1st and 2nd prediction (model must not be confused).
  static const double minimumGap = 0.50;

  // Minimum share of "leaf-like" (green/yellow-green) pixels in the photo.
  // Raise it (e.g. 0.30) to be stricter, lower it (e.g. 0.12) if real
  // leaves are being rejected.
  static const double minimumLeafRatio = 0.20;

  // Cross-check: the same photo is also run through the other two crop
  // models. If another crop's model is MORE confident than this crop's model
  // by more than this margin, the photo belongs to another crop -> invalid.
  // Lower it (e.g. 0.0) to be stricter, raise it (e.g. 0.05) if real leaves
  // of this crop get rejected.
  static const bool enableCrossCheck = true;
  static const double crossCheckMargin = 0.02;

  // "Healthy" results are the ones a wrong crop usually produces, so they
  // need a higher confidence than disease results.
  static const double minimumHealthyConfidence = 0.97;

  // Crop groups. A label that mentions a crop from a DIFFERENT group is rejected.
  static const Map<String, List<String>> _cropKeywords = {
    'tomato': ['tomato'],
    'rice': ['rice', 'paddy'],
    'maize': ['maize', 'corn', 'maze'],
    'other': [
      'potato',
      'wheat',
      'cotton',
      'sugarcane',
      'apple',
      'grape',
      'pepper',
      'soybean',
      'cherry',
      'peach',
      'orange',
      'strawberry',
      'squash',
      'blueberry',
      'raspberry',
    ],
  };

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      loadModel();
    });
  }

  String get cropName {
    return widget.title.trim().toLowerCase().replaceAll('leaf', '').trim();
  }

  /// Normalised crop group for the current page: tomato / rice / maize
  String get cropGroup {
    final c = cropName;
    if (c == 'rice' || c == 'paddy') return 'rice';
    if (c == 'maize' || c == 'corn' || c == 'maze') return 'maize';
    return c;
  }

  // --------------------------------------------------
  // LOAD MODEL - ONLY 3 CROPS
  // --------------------------------------------------
  Future<void> loadModel() async {
    if (!mounted) return;

    setState(() {
      _isLoadingModel = true;
      _modelError = null;
      _isModelReady = false;
    });

    try {
      String? modelPath;
      String? labelsPath;

      switch (cropName) {
        case 'tomato':
          modelPath = tomatoDiseaseModel;
          labelsPath = tomatoDiseasetxt;
          break;

        case 'rice':
        case 'paddy':
          modelPath = riceDiseaseModel;
          labelsPath = riceDiseasetxt;
          break;

        case 'maize':
        case 'corn':
        case 'maze':
          modelPath = cornDiseaseModel;
          labelsPath = cornDiseasetxt;
          break;

        default:
          throw Exception('Only Tomato, Rice and Maize are supported');
      }

      debugPrint('Loading: $modelPath');
      debugPrint('Labels: $labelsPath');

      final result = await Tflite.loadModel(
        model: modelPath,
        labels: labelsPath,
        isAsset: true,
      ).timeout(
        const Duration(seconds: 15),
        onTimeout: () => throw Exception('Model load timeout'),
      );

      debugPrint('Model loaded: $result');

      if (!mounted) return;

      setState(() {
        _isModelReady = true;
        _isLoadingModel = false;
        _modelError = null;
      });
    } catch (e) {
      debugPrint('MODEL ERROR: $e');
      if (!mounted) return;
      setState(() {
        _isModelReady = false;
        _isLoadingModel = false;
        _modelError = e.toString();
      });
    }
  }

  @override
  void dispose() {
    try {
      Tflite.close();
    } catch (_) {}
    super.dispose();
  }

  // --------------------------------------------------
  // PICK IMAGE
  // --------------------------------------------------
  Future<void> pickImage(bool isCamera) async {
    if (_isPickingImage || _isDetecting) return;

    if (!_isModelReady) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Model is loading, please wait...')),
      );
      return;
    }

    setState(() => _isPickingImage = true);

    try {
      final image = await ImagePicker().pickImage(
        source: isCamera ? ImageSource.camera : ImageSource.gallery,
        imageQuality: 85,
        maxWidth: 800,
        maxHeight: 800,
      );

      if (image == null || !mounted) return;

      _imageFile = File(image.path);
      await classifyImage(_imageFile!);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Image failed: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isPickingImage = false);
    }
  }

  // --------------------------------------------------
  // CHECK 1: DOES THE PHOTO LOOK LIKE A LEAF AT ALL?
  // Rejects people, rooms, objects, animals, screens etc.
  // by measuring how many pixels are green / yellow-green.
  // --------------------------------------------------
  Future<double> leafPixelRatio(File file) async {
    try {
      final bytes = await file.readAsBytes();
      final codec = await ui.instantiateImageCodec(bytes, targetWidth: 96);
      final frame = await codec.getNextFrame();
      final img = frame.image;
      final data = await img.toByteData(format: ui.ImageByteFormat.rawRgba);

      if (data == null) {
        img.dispose();
        codec.dispose();
        return 0.0;
      }

      final total = img.width * img.height;
      int leafPixels = 0;

      for (int i = 0; i < total; i++) {
        final r = data.getUint8(i * 4) / 255.0;
        final g = data.getUint8(i * 4 + 1) / 255.0;
        final b = data.getUint8(i * 4 + 2) / 255.0;

        final maxC = math.max(r, math.max(g, b));
        final minC = math.min(r, math.min(g, b));
        final delta = maxC - minC;

        // Skip very dark, grey/white pixels
        if (maxC < 0.15 || delta < 0.08) continue;
        final saturation = delta / maxC;
        if (saturation < 0.15) continue;

        double hue;
        if (maxC == r) {
          hue = 60 * (((g - b) / delta) % 6);
        } else if (maxC == g) {
          hue = 60 * (((b - r) / delta) + 2);
        } else {
          hue = 60 * (((r - g) / delta) + 4);
        }
        if (hue < 0) hue += 360;

        // 45 - 170 degrees = yellow-green to green-cyan (leaf colours)
        if (hue >= 45 && hue <= 170) leafPixels++;
      }

      img.dispose();
      codec.dispose();

      return total == 0 ? 0.0 : leafPixels / total;
    } catch (e) {
      debugPrint('Leaf ratio error: $e');
      return 0.0; // if we cannot verify, treat as invalid
    }
  }

  // --------------------------------------------------
  // CHECK 2 + 3 + 4: MODEL RESULT MUST MATCH THIS CROP
  // --------------------------------------------------
  bool isMatchingImage(String label, double confidence, double secondConfidence) {
    final l = label.toLowerCase().trim();

    // 1. Unknown / background / person etc. -> invalid
    const badWords = [
      'unknown',
      'not a plant',
      'not plant',
      'non plant',
      'non-plant',
      'background',
      'invalid',
      'person',
      'human',
      'face',
      'animal',
      'object',
      'no plant',
      'other',
      'random',
      'negative',
    ];
    for (final w in badWords) {
      if (l == w || l.contains(w)) {
        debugPrint('Rejected: unknown/background label: $l');
        return false;
      }
    }

    // 2. Confidence must be high
    if (confidence < minimumConfidence) {
      debugPrint('Rejected: low confidence $confidence');
      return false;
    }

    // 2b. "Healthy" needs extra confidence (wrong-crop photos usually end
    // up as "healthy")
    if (l.contains('healthy') && confidence < minimumHealthyConfidence) {
      debugPrint('Rejected: healthy with low confidence $confidence');
      return false;
    }

    // 3. Model must not be confused between two classes
    if ((confidence - secondConfidence) < minimumGap) {
      debugPrint('Rejected: model confused, gap ${confidence - secondConfidence}');
      return false;
    }

    // 4. Label must not belong to a different crop
    final current = cropGroup;
    if (!_cropKeywords.containsKey(current)) return false;

    for (final entry in _cropKeywords.entries) {
      if (entry.key == current) continue;
      for (final word in entry.value) {
        if (l.contains(word)) {
          debugPrint('Rejected: label "$l" belongs to ${entry.key}, page is $current');
          return false;
        }
      }
    }

    return true;
  }

  // --------------------------------------------------
  // CHECK 5: CROSS-CHECK WITH THE OTHER CROP MODELS
  // A tomato leaf inside the Rice page would be called "healthy" by the
  // rice model. The tomato model, however, will be even more confident on
  // it, so we compare and reject when another crop fits better.
  // --------------------------------------------------
  List<String>? _modelFiles(String crop) {
    switch (crop) {
      case 'tomato':
        return [tomatoDiseaseModel, tomatoDiseasetxt];
      case 'rice':
        return [riceDiseaseModel, riceDiseasetxt];
      case 'maize':
        return [cornDiseaseModel, cornDiseasetxt];
    }
    return null;
  }

  Future<bool> belongsToThisCrop(File image, double ownConfidence) async {
    final own = _modelFiles(cropGroup);
    if (own == null) return false;

    bool belongs = true;

    try {
      for (final crop in ['tomato', 'rice', 'maize']) {
        if (crop == cropGroup) continue;

        final files = _modelFiles(crop);
        if (files == null) continue;

        await Tflite.loadModel(
          model: files[0],
          labels: files[1],
          isAsset: true,
        ).timeout(const Duration(seconds: 10));

        final out = await Tflite.runModelOnImage(
          path: image.path,
          imageMean: 0.0,
          imageStd: 255.0,
          numResults: 1,
          threshold: 0.0,
          asynch: true,
        ).timeout(const Duration(seconds: 10));

        if (out != null && out.isNotEmpty && out[0]['confidence'] is num) {
          final otherConfidence = (out[0]['confidence'] as num).toDouble();
          debugPrint('Cross-check $crop: $otherConfidence (own: $ownConfidence)');

          if (otherConfidence > ownConfidence + crossCheckMargin) {
            belongs = false;
            break;
          }
        }
      }
    } catch (e) {
      // If the cross-check itself fails, do not block the user
      debugPrint('Cross-check error: $e');
    } finally {
      // Always put this crop's own model back
      try {
        await Tflite.loadModel(
          model: own[0],
          labels: own[1],
          isAsset: true,
        ).timeout(const Duration(seconds: 10));
      } catch (e) {
        debugPrint('Reload own model error: $e');
        if (mounted) {
          setState(() {
            _isModelReady = false;
            _modelError = 'Model reload failed: $e';
          });
        }
      }
    }

    return belongs;
  }

  // --------------------------------------------------
  // CLASSIFY
  // --------------------------------------------------
  Future<void> classifyImage(File image) async {
    if (_isDetecting) return;

    setState(() => _isDetecting = true);

    try {
      // STEP 1: Is it even a leaf-like picture? (before running the model)
      final ratio = await leafPixelRatio(image);
      debugPrint('Leaf pixel ratio: $ratio');

      if (!mounted) return;

      if (ratio < minimumLeafRatio) {
        debugPrint('Rejected: not enough leaf-coloured pixels ($ratio)');
        showUnknownImage();
        return;
      }

      // STEP 2: Run the model.
      // IMPORTANT: threshold must be 0.0, otherwise the 2nd prediction is
      // filtered out and the "gap" check never works.
      final output = await Tflite.runModelOnImage(
        path: image.path,
        imageMean: 0.0,
        imageStd: 255.0,
        numResults: 3,
        threshold: 0.0,
        asynch: true,
      ).timeout(
        const Duration(seconds: 10),
        onTimeout: () => throw Exception('Detection timeout'),
      );

      if (!mounted) return;

      debugPrint('Output: $output');

      if (output == null || output.isEmpty) {
        showUnknownImage();
        return;
      }

      // Sort by confidence so we are sure which is 1st and 2nd
      final results = List<Map<dynamic, dynamic>>.from(output);
      results.sort((a, b) {
        final ca = a['confidence'] is num ? (a['confidence'] as num).toDouble() : 0.0;
        final cb = b['confidence'] is num ? (b['confidence'] as num).toDouble() : 0.0;
        return cb.compareTo(ca);
      });

      final label = results[0]['label']?.toString() ?? '';
      final confidence = results[0]['confidence'] is num
          ? (results[0]['confidence'] as num).toDouble()
          : 0.0;

      double secondConfidence = 0.0;
      if (results.length > 1 && results[1]['confidence'] is num) {
        secondConfidence = (results[1]['confidence'] as num).toDouble();
      }

      debugPrint('Predicted: $label - $confidence - 2nd: $secondConfidence');

      // STEP 3: Must match this crop, otherwise invalid
      if (label.isEmpty || !isMatchingImage(label, confidence, secondConfidence)) {
        showUnknownImage();
        return;
      }

      // STEP 4: Make sure no other crop fits this photo better
      if (enableCrossCheck) {
        final belongs = await belongsToThisCrop(image, confidence);
        if (!mounted) return;
        if (!belongs) {
          debugPrint('Rejected: photo belongs to another crop');
          showUnknownImage();
          return;
        }
      }

      Provider.of<DetectionProvider>(context, listen: false)
          .getDetectionDetail(widget.title, label);

      displayResult(label);
    } catch (e) {
      debugPrint('CLASSIFY ERROR: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Detection failed: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isDetecting = false);
    }
  }

  void showUnknownImage() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20.r)),
      ),
      builder: (context) {
        return SafeArea(
          child: Padding(
            padding: EdgeInsets.all(20.w),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Remix.error_warning_line, color: Colors.orange, size: 65.sp),
                SizedBox(height: 15.h),
                Text('Not a Valid Crop',
                    style: TextStyle(fontSize: 25.sp, fontWeight: FontWeight.w900)),
                SizedBox(height: 10.h),
                if (_imageFile != null)
                  ClipRRect(
                    borderRadius: BorderRadius.circular(15.r),
                    child: Image.file(_imageFile!,
                        height: 150.h, width: 180.w, fit: BoxFit.cover),
                  ),
                SizedBox(height: 15.h),
                Text(
                  'This is not a valid crop.\n\nPlease select a clear picture of ${widget.title} leaf only.',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 16.sp, fontWeight: FontWeight.w500),
                ),
                SizedBox(height: 20.h),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Try Another Image'),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  void displayResult(String diagnosis) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      isDismissible: true,
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20.r)),
      ),
      builder: (context) {
        return SafeArea(
          child: Consumer<DetectionProvider>(
            builder: (context, value, child) {
              if (value.isDetectionLoading == true) {
                return SizedBox(
                  height: 300.h,
                  child: Center(
                    child: CircularProgressIndicator(
                      strokeWidth: 5,
                      color: Theme.of(context).primaryColor,
                    ),
                  ),
                );
              }
              return Container(
                height: 400.h,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.vertical(top: Radius.circular(20.r)),
                  border: Border.all(
                    color: Theme.of(context).primaryColor.withOpacity(0.8),
                    width: 3.w,
                  ),
                ),
                padding: EdgeInsets.all(12.w),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Align(
                      alignment: Alignment.centerRight,
                      child: GestureDetector(
                        onTap: () => Navigator.pop(context),
                        child: Icon(Remix.close_line, size: 30.sp),
                      ),
                    ),
                    Text(
                      diagnosis.isEmpty
                          ? 'Unknown'
                          : diagnosis[0].toUpperCase() + diagnosis.substring(1).toLowerCase(),
                      style: TextStyle(fontSize: 26.sp, fontWeight: FontWeight.w900),
                    ),
                    SizedBox(height: 10.h),
                    Row(
                      children: [
                        Text(
                          value.classDetection.isEmpty ? '' : 'Class: ',
                          style: TextStyle(fontSize: 20.sp, fontWeight: FontWeight.w600),
                        ),
                        Expanded(
                          child: Text(
                            value.classDetection,
                            style: TextStyle(fontSize: 20.sp, fontWeight: FontWeight.w800),
                          ),
                        ),
                      ],
                    ),
                    SizedBox(height: 10.h),
                    Expanded(
                      child: SingleChildScrollView(
                        child: Text(
                          value.details,
                          style: TextStyle(fontSize: 18.sp, fontWeight: FontWeight.w600),
                        ),
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        );
      },
    );
  }

  final textStyle = TextStyle(
    fontFamily: GoogleFonts.poppins(fontWeight: FontWeight.w700).fontFamily,
  );

  @override
  Widget build(BuildContext context) {
    return Scaffold(body: SafeArea(child: body(context)));
  }

  Widget body(BuildContext context) {
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: 10.w),
      child: SingleChildScrollView(
        physics: const BouncingScrollPhysics(),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Row(
              children: [
                AnimatedPress(
                  child: IconButton(
                    onPressed: () => Navigator.pop(context),
                    icon: Icon(Remix.arrow_left_s_line, size: 26.sp),
                  ),
                ),
                Text('back', style: TextStyle(fontSize: 20.sp, fontWeight: FontWeight.w500)),
              ],
            ),
            SizedBox(height: 20.h),
            Stack(
              children: [
                Container(
                  width: double.infinity,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(20.r),
                    color: Color(int.parse(widget.color)),
                  ),
                  child: Hero(
                    tag: widget.title,
                    child: Image.asset(widget.imagePath,
                        height: 175.h, width: 400.w, fit: BoxFit.contain),
                  ),
                ),
                Positioned(
                  top: 60.h,
                  left: 10.w,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(widget.title,
                          style: textStyle.copyWith(fontSize: 34.sp, color: Colors.white)),
                      Text('Identifier',
                          style: TextStyle(fontSize: 24.sp, color: Colors.white, height: 0.6.h)),
                    ],
                  ),
                ),
              ],
            ),
            SizedBox(height: 35.h),
            Text(
              'FarmAssist',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.displayMedium!.copyWith(
                    fontFamily: GoogleFonts.righteous().fontFamily,
                    fontSize: 34.sp,
                    fontWeight: FontWeight.bold,
                  ),
            ),
            SizedBox(height: 10.h),
            Text('Supporting Farmers in',
                textAlign: TextAlign.center, style: textStyle.copyWith(fontSize: 22.sp)),
            Text('Safeguarding their Crops Health',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 18.sp, fontWeight: FontWeight.w700)),
            SizedBox(height: 25.h),
            if (_isLoadingModel)
              Column(
                children: [
                  const CircularProgressIndicator(),
                  SizedBox(height: 10.h),
                  const Text('Loading disease detection model...'),
                ],
              ),
            if (_modelError != null)
              Padding(
                padding: EdgeInsets.symmetric(vertical: 10.h),
                child: Column(
                  children: [
                    Text('Model loading failed: $_modelError',
                        style: const TextStyle(color: Colors.red),
                        textAlign: TextAlign.center),
                    SizedBox(height: 8.h),
                    ElevatedButton(
                      onPressed: () => loadModel(),
                      child: const Text('Retry'),
                    ),
                  ],
                ),
              ),
            if (_isDetecting || _isPickingImage)
              Padding(
                padding: EdgeInsets.symmetric(vertical: 10.h),
                child: Column(
                  children: [
                    const CircularProgressIndicator(),
                    SizedBox(height: 8.h),
                    const Text('Analyzing plant image...'),
                  ],
                ),
              ),
            SizedBox(height: 10.h),
            DetectButton(
              isSecondBtn: true,
              onTap: (!_isModelReady || _isDetecting || _isPickingImage)
                  ? () {}
                  : () => pickImage(true),
              title: 'Take picture',
              subTitle: 'of your plant',
              icon: Remix.camera_line,
            ),
            SizedBox(height: 15.h),
            DetectButton(
              onTap: (!_isModelReady || _isDetecting || _isPickingImage)
                  ? () {}
                  : () => pickImage(false),
              title: 'Import',
              subTitle: 'from your gallery',
              icon: Remix.gallery_view_2,
            ),
            SizedBox(height: 20.h),
          ],
        ),
      ),
    );
  }
}