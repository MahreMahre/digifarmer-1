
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
  String? _modelError;

  late Future<void> _modelLoadFuture;

  @override
  void initState() {
    super.initState();

    // Initialize model only once when page opens.
    _modelLoadFuture = loadModel();
  }

  // --------------------------------------------------
  // LOAD TENSORFLOW MODEL
  // --------------------------------------------------

  Future<void> loadModel() async {
    try {
      debugPrint('Loading model for ${widget.title}');

      String? modelPath;
      String? labelsPath;

      if (widget.title == 'Rice Leaf') {
        modelPath = riceDiseaseModel;
        labelsPath = riceDiseasetxt;
      } else if (widget.title == 'Wheat Leaf') {
        modelPath = wheatDiseaseModel;
        labelsPath = wheatDiseasetxt;
      } else if (widget.title == 'Tomato Leaf') {
        modelPath = tomatoDiseaseModel;
        labelsPath = tomatoDiseasetxt;
      } else if (widget.title == 'Sugarcane Leaf') {
        modelPath = sugarcaneDiseaseModel;
        labelsPath = sugarcaneDiseasetxt;
      } else if (widget.title == 'Cotton Leaf') {
        modelPath = cottonDiseaseModel;
        labelsPath = cottonDiseasetxt;
      } else if (widget.title == 'Maize Leaf') {
        modelPath = cornDiseaseModel;
        labelsPath = cornDiseasetxt;
      } else if (widget.title == 'Plant Health') {
        modelPath = plantHealthModel;
        labelsPath = plantHealthtxt;
      } else {
        throw Exception('Unknown crop: ${widget.title}');
      }

      // Load selected crop model.
      final result = await Tflite.loadModel(
        model: modelPath,
        labels: labelsPath,
        isAsset: true,
      );

      if (!mounted) return;

      setState(() {
        _isModelReady = true;
        _modelError = null;
      });

      debugPrint('Model loaded successfully: $result');
    } catch (e, stackTrace) {
      debugPrint('MODEL LOADING ERROR: $e');
      debugPrint('$stackTrace');

      if (!mounted) return;

      setState(() {
        _isModelReady = false;
        _modelError = e.toString();
      });
    }
  }

  // --------------------------------------------------
  // CLOSE MODEL
  // --------------------------------------------------

  @override
  void dispose() {
    _isModelReady = false;

    // Close interpreter when leaving detection page.
    Tflite.close();

    super.dispose();
  }

  // --------------------------------------------------
  // PICK IMAGE FROM CAMERA OR GALLERY
  // --------------------------------------------------

  Future<void> pickImage(bool isCamera) async {
    if (_isPickingImage || _isDetecting) return;

    setState(() {
      _isPickingImage = true;
    });

    try {
      final image = await ImagePicker().pickImage(
        source: isCamera
            ? ImageSource.camera
            : ImageSource.gallery,
      );

      if (image == null || !mounted) return;

      _imageFile = File(image.path);

      // Wait for image classification to finish.
      await classifyImage(_imageFile!);
    } catch (e) {
      debugPrint('IMAGE PICKER ERROR: $e');

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Image selection failed: $e'),
          ),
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

  // --------------------------------------------------
  // CLASSIFY IMAGE
  // --------------------------------------------------

  Future<void> classifyImage(File image) async {
    if (_isDetecting) return;

    setState(() {
      _isDetecting = true;
    });

    try {
      // Make sure model loading is completed.
      await _modelLoadFuture;

      if (!mounted) return;

      if (!_isModelReady) {
        throw Exception(
          _modelError ?? 'TensorFlow model is not ready.',
        );
      }

      debugPrint('Starting image detection...');

      // Run TensorFlow Lite model.
      final output = await Tflite.runModelOnImage(
        path: image.path,
        imageMean: 0.0,
        imageStd: 255.0,
        numResults: 2,
        threshold: 0.2,
        asynch: false,
      );

      if (!mounted) return;

      debugPrint('Detection output: $output');

      if (output == null || output.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'No disease detected. Please try another image.',
            ),
          ),
        );

        return;
      }

      final label = output[0]['label']?.toString();

      if (label == null || label.isEmpty) {
        throw Exception('Invalid detection result.');
      }

      // Get disease information from provider.
      Provider.of<DetectionProvider>(
        context,
        listen: false,
      ).getDetectionDetail(
        widget.title,
        label,
      );

      // Display result.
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

  // --------------------------------------------------
  // DISPLAY DETECTION RESULT
  // --------------------------------------------------

  void displayResult(String diagnosis) {
    showModalBottomSheet(
      isScrollControlled: true,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.only(
          topLeft: Radius.circular(20.r),
          topRight: Radius.circular(20.r),
        ),
      ),
      isDismissible: true,
      context: context,
      builder: (context) {
        return Consumer<DetectionProvider>(
          builder: (context, value, child) {
            String type = value.classDetection;
            String description = value.details;

            if (value.isDetectionLoading == true) {
              return Center(
                child: CircularProgressIndicator(
                  strokeWidth: 5,
                  color: Theme.of(context).primaryColor,
                ),
              );
            }

            return Container(
              height: 400.h,
              decoration: BoxDecoration(
                color: Colors.transparent,
                borderRadius: BorderRadius.only(
                  topLeft: Radius.circular(20.r),
                  topRight: Radius.circular(20.r),
                ),
                border: Border.all(
                  color: Theme.of(context)
                      .primaryColor
                      .withOpacity(0.8),
                  width: 3.w,
                ),
              ),
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: 10.w,
                  vertical: 10.h,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        GestureDetector(
                          onTap: () {
                            Navigator.pop(context);
                          },
                          child: Container(
                            margin: EdgeInsets.only(
                              right: 10.w,
                              top: 5.h,
                            ),
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: Theme.of(context)
                                    .primaryColor
                                    .withOpacity(0.8),
                                width: 3.w,
                              ),
                            ),
                            child: Icon(
                              Remix.close_line,
                              size: 30.sp,
                            ),
                          ),
                        ),
                      ],
                    ),

                    Text(
                      diagnosis.isEmpty
                          ? 'Unknown'
                          : diagnosis[0].toUpperCase() +
                              diagnosis.substring(1).toLowerCase(),
                      style: TextStyle(
                        fontSize: 26.sp,
                        fontWeight: FontWeight.w900,
                      ),
                    ),

                    SizedBox(height: 10.h),

                    Row(
                      children: [
                        Text(
                          type.isEmpty ? '' : 'Class: ',
                          style: TextStyle(
                            fontSize: 20.sp,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        Expanded(
                          child: Text(
                            type,
                            style: TextStyle(
                              fontSize: 20.sp,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                      ],
                    ),

                    SizedBox(height: 10.h),

                    Expanded(
                      child: SingleChildScrollView(
                        child: Text(
                          description,
                          style: TextStyle(
                            fontSize: 20.sp,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  // --------------------------------------------------
  // TEXT STYLE
  // --------------------------------------------------

  final textStyle = TextStyle(
    fontFamily: GoogleFonts.poppins(
      fontWeight: FontWeight.w700,
    ).fontFamily,
  );

  // --------------------------------------------------
  // MAIN BUILD
  // --------------------------------------------------

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: body(context),
      ),
    );
  }

  // --------------------------------------------------
  // PAGE UI
  // --------------------------------------------------

  Widget body(BuildContext context) {
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: 10.w),
      child: Column(
        children: [
          // Back button
          Row(
            children: [
              AnimatedPress(
                child: IconButton(
                  onPressed: () {
                    Navigator.pop(context);
                  },
                  icon: Icon(
                    Remix.arrow_left_s_line,
                    size: 26.sp,
                  ),
                ),
              ),

              Text(
                'back',
                style: TextStyle(
                  fontSize: 20.sp,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),

          SizedBox(height: 20.h),

          // Crop image header
          Stack(
            children: [
              Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(20.r),
                  color: Color(
                    int.parse(widget.color),
                  ),
                ),
                child: Hero(
                  tag: widget.title,
                  child: Image.asset(
                    widget.imagePath,
                    height: 175.h,
                    width: 400.w,
                    fit: BoxFit.contain,
                  ),
                ),
              ),

              Positioned(
                top: 60.h,
                left: 10.w,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      widget.title,
                      style: textStyle.copyWith(
                        fontSize: 34.sp,
                        color: const Color(0xFFFFFFFF),
                      ),
                    ),

                    Text(
                      'Identifier',
                      style: TextStyle(
                        fontSize: 24.sp,
                        color: Colors.white,
                        height: 0.6.h,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),

          SizedBox(height: 35.h),

          // App title
          Text(
            'Digifarmer',
            style: Theme.of(context)
                .textTheme
                .displayMedium!
                .copyWith(
                  fontFamily: GoogleFonts.righteous().fontFamily,
                  fontSize: 34.sp,
                  fontWeight: FontWeight.bold,
                ),
          ),

          SizedBox(height: 10.h),

          Text(
            'Supporting Farmers in ',
            style: textStyle.copyWith(
              fontSize: 22.sp,
            ),
          ),

          Text(
            'Safegauarding their Crops Health',
            style: TextStyle(
              fontSize: 18.sp,
              fontWeight: FontWeight.w700,
            ),
          ),

          SizedBox(height: 25.h),

          // Model loading status
          if (!_isModelReady && _modelError == null)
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
              child: Text(
                'Model loading failed: $_modelError',
                style: const TextStyle(
                  color: Colors.red,
                ),
                textAlign: TextAlign.center,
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

          // Camera button
          DetectButton(
            isSecondBtn: true,
            onTap: (!_isModelReady ||
                    _isDetecting ||
                    _isPickingImage)
                ? () {}
                : () => pickImage(true),
            title: 'Take picture',
            subTitle: 'of your plant',
            icon: Remix.camera_line,
          ),

          SizedBox(height: 15.h),

          // Gallery button
          DetectButton(
            onTap: (!_isModelReady ||
                    _isDetecting ||
                    _isPickingImage)
                ? () {}
                : () => pickImage(false),
            title: 'Import',
            subTitle: 'from your gallery',
            icon: Remix.gallery_view_2,
          ),
        ],
      ),
    );
  }
}
