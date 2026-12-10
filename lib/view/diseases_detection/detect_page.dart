import 'dart:io';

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

  static const double minimumConfidence = 0.80;

  @override
  void initState() {
    super.initState();
    // Page khulte hi model load karo, build ke baad
    WidgetsBinding.instance.addPostFrameCallback((_) {
      loadModel();
    });
  }

  String get cropName {
    return widget.title.trim().toLowerCase().replaceAll('leaf', '').trim();
  }

  // --------------------------------------------------
  // LOAD MODEL - FIXED LOADING STUCK ISSUE
  // --------------------------------------------------
  Future<void> loadModel() async {
    if (!mounted) return;

    setState(() {
      _isLoadingModel = true;
      _modelError = null;
      _isModelReady = false;
    });

    try {
      debugPrint('Loading model for ${widget.title} - crop: $cropName');

      String? modelPath;
      String? labelsPath;

      switch (cropName) {
        case 'wheat':
          modelPath = wheatDiseaseModel;
          labelsPath = wheatDiseasetxt;
          break;
        case 'tomato':
          modelPath = tomatoDiseaseModel;
          labelsPath = tomatoDiseasetxt;
          break;
        case 'sugarcane':
          modelPath = sugarcaneDiseaseModel;
          labelsPath = sugarcaneDiseasetxt;
          break;
        case 'cotton':
          modelPath = cottonDiseaseModel;
          labelsPath = cottonDiseasetxt;
          break;
        case 'maize':
        case 'corn':
          modelPath = cornDiseaseModel;
          labelsPath = cornDiseasetxt;
          break;
        case 'rice':
        case 'paddy':
          modelPath = riceDiseaseModel;
          labelsPath = riceDiseasetxt;
          break;
        case 'plant health':
          modelPath = plantHealthModel;
          labelsPath = plantHealthtxt;
          break;
        default:
          throw Exception('Unknown crop: ${widget.title} / $cropName');
      }

      debugPrint('Model path: $modelPath');
      debugPrint('Labels path: $labelsPath');

      // IMPORTANT: Pehli dafa close MAT karo, isi se hang hota tha
      // Sirf tab close karo jab pehle se koi model loaded ho
      // Is liye yahan close hata diya hai

      final result = await Tflite.loadModel(
        model: modelPath,
        labels: labelsPath,
        isAsset: true,
      ).timeout(
        const Duration(seconds: 15),
        onTimeout: () {
          throw Exception('Model load timeout - file bari hai ya path ghalat hai');
        },
      );

      debugPrint('Model loaded successfully: $result');

      if (!mounted) return;

      setState(() {
        _isModelReady = true;
        _isLoadingModel = false;
        _modelError = null;
      });
    } catch (e, stackTrace) {
      debugPrint('MODEL LOADING ERROR: $e');
      debugPrint('$stackTrace');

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
        const SnackBar(content: Text('Model abhi loading hai, thora wait karo...')),
      );
      return;
    }

    setState(() {
      _isPickingImage = true;
    });

    try {
      final image = await ImagePicker().pickImage(
        source: isCamera ? ImageSource.camera : ImageSource.gallery,
        imageQuality: 80,
        maxWidth: 800,
        maxHeight: 800,
      );

      if (image == null || !mounted) return;

      _imageFile = File(image.path);
      await classifyImage(_imageFile!);
    } catch (e) {
      debugPrint('IMAGE PICKER ERROR: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Image selection failed: $e')),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _isPickingImage = false;
        });
      }
    }
  }

  bool isUnknownLabel(String label) {
    final normalized = label.trim().toLowerCase();
    return normalized == 'unknown' ||
        normalized.contains('not a plant') ||
        normalized.contains('not plant') ||
        normalized.contains('non plant') ||
        normalized.contains('non-plant') ||
        normalized.contains('background') ||
        normalized.contains('invalid') ||
        normalized.contains('person') ||
        normalized.contains('human') ||
        normalized.contains('face') ||
        normalized.contains('animal') ||
        normalized.contains('object') ||
        normalized.contains('no plant') ||
        normalized.contains('other');
  }

  bool isLabelForCurrentCrop(String label) {
    final l = label.toLowerCase();
    final current = cropName;

    if (l.contains('healthy')) return true;
    if (l.contains(current)) return true;

    final allCrops = [
      'potato',
      'tomato',
      'wheat',
      'sugarcane',
      'cotton',
      'maize',
      'corn',
      'rice',
      'paddy',
      'apple',
      'grape',
      'pepper',
    ];
    for (final other in allCrops) {
      if (other != current && l.contains(other)) {
        debugPrint('Wrong crop: $l, expected: $current');
        return false;
      }
    }
    return true;
  }

  // --------------------------------------------------
  // CLASSIFY - FAST, SINGLE MODEL
  // --------------------------------------------------
  Future<void> classifyImage(File image) async {
    if (_isDetecting) return;

    setState(() {
      _isDetecting = true;
    });

    try {
      if (!_isModelReady) {
        throw Exception('Model is not ready.');
      }

      debugPrint('Starting detection for $cropName...');

      final output = await Tflite.runModelOnImage(
        path: image.path,
        imageMean: 0.0,
        imageStd: 255.0,
        numResults: 3,
        threshold: 0.4,
        asynch: true,
      ).timeout(
        const Duration(seconds: 10),
        onTimeout: () {
          throw Exception('Detection timeout');
        },
      );

      if (!mounted) return;

      debugPrint('Detection output: $output');

      if (output == null || output.isEmpty) {
        showUnknownImage();
        return;
      }

      final label = output[0]['label']?.toString();
      final confidenceValue = output[0]['confidence'];
      final confidence = confidenceValue is num ? confidenceValue.toDouble() : 0.0;

      double secondConfidence = 0.0;
      if (output.length > 1 && output[1]['confidence'] is num) {
        secondConfidence = (output[1]['confidence'] as num).toDouble();
      }

      debugPrint('Predicted: $label - $confidence, 2nd: $secondConfidence');

      if (label == null ||
          label.isEmpty ||
          isUnknownLabel(label) ||
          !isLabelForCurrentCrop(label) ||
          confidence < minimumConfidence ||
          (confidence - secondConfidence < 0.15 && confidence < 0.90)) {
        showUnknownImage(
          customMessage:
              'This is not a valid ${widget.title} image.\n\nPlease select a clear picture of ${widget.title} leaf only.',
        );
        return;
      }

      Provider.of<DetectionProvider>(context, listen: false)
          .getDetectionDetail(widget.title, label);

      displayResult(label);
    } catch (e, stackTrace) {
      debugPrint('CLASSIFICATION ERROR: $e');
      debugPrint('$stackTrace');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Detection failed: $e'),
            duration: const Duration(seconds: 4),
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _isDetecting = false;
        });
      }
    }
  }

  void showUnknownImage({String? customMessage}) {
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
                Text('Invalid Picture',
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
                  customMessage ??
                      'The selected image could not be confidently identified as a supported ${widget.title} image.\n\nPlease select a clear picture of the correct crop leaf.',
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

            // LOADING STATE - AB ATKEGA NAHI, 15 SEC BAAD ERROR DEGA
            if (_isLoadingModel)
              Column(
                children: [
                  const CircularProgressIndicator(),
                  SizedBox(height: 10.h),
                  const Text('Loading disease detection model...'),
                ],
              ),

            // ERROR STATE - RETRY BUTTON KE SAATH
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
                      child: const Text('Retry Loading Model'),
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