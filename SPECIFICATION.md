# HDRer — Professional Imaging Platform Specification

Status: Target specification and implementation roadmap requirements. Features listed here are not claims of existing implementation. Follow repository AGENTS.md. Baseline constraints: Flutter-native application for Android and iOS, C++17 versioned C ABI for processing engines, OpenCV 5.x, personal deployment. Any Python or Termux code is legacy: it may be kept as a test oracle or prototyping aid and is not a deployment target.

Feature tags used in this document:

- **[H]** Verifiable on a desktop host using the regression dataset and headless harness.
- **[D]** Requires physical-device validation on Android and/or iOS.

## Role and Objective

Act as a senior software architect, computational photography engineer, imaging specialist, and mobile application developer.

Build HDRer as a complete, professional-grade imaging application for Android and iOS. It is a Flutter-native application, with native platform code where Flutter abstractions cannot reach the hardware or performance required.

The application must combine professional camera controls, digital asset management, RAW processing, computational photography, HDR merging, panorama stitching, image editing, video recording, and project management into a unified workspace.

Prioritize output quality, reliability, technical accuracy, performance, extensibility, and usability.

## 1. Architectural Requirements

### 1.1 General

- Audit the existing repository before making changes.
- Preserve working functionality and existing project compatibility, including project-file formats, until a documented migration exists.
- Follow existing AGENTS.md instructions.
- Use modular, maintainable, strongly typed architecture.
- Avoid placeholder functionality and simulated hardware capabilities.
- Support offline operation.
- Maintain comprehensive technical documentation.
- Research appropriate algorithms and use maintained libraries. Avoid unnecessary dependencies and speculative abstractions.

### 1.2 Layering

- Separate UI (Flutter), domain logic (Dart), storage, native camera services (Kotlin/Swift), and image-processing engines (C++17).
- Processing engines must have no dependency on Flutter, Dart, or any UI types.
- Engines must be buildable and testable standalone on a desktop host, without a device or emulator.
- Use native implementations when Flutter abstractions introduce technical limitations.

### 1.3 Engine Boundary (C ABI)

- Expose the engines through a versioned C ABI. The Dart FFI binding is the primary contract between app and engine.
- Generate Dart bindings from the C headers (e.g. ffigen). Do not hand-maintain them.
- Negotiate the ABI version at startup and fail with a clear diagnostic on mismatch.
- No C++ types, exceptions, or STL across the boundary. Use opaque handles, explicit ownership rules, and error codes with retrievable messages.
- Run long jobs off the UI thread (Dart isolates or native worker threads). The boundary must support progress reporting, cancellation tokens, and resumable jobs.
- Image data crosses the boundary by buffer or file handle, not by copying full-resolution frames through Dart objects.

### 1.4 Platform Services

- Camera, codec, and photo-library access live in platform-specific native modules behind a common Dart interface (platform channels, Pigeon, or FFI as appropriate).
- Select implementations according to actual platform support (Camera2/CameraX and MediaCodec on Android, AVFoundation and VideoToolbox on iOS).
- Use scoped storage mechanisms (SAF, MediaStore, PhotoKit). Do not request unnecessary broad storage access.

### 1.5 Native Build and Packaging

- Maintain reproducible cross-compilation of OpenCV 5.x, LibRaw, and other native dependencies for Android (NDK; arm64-v8a required) and iOS (xcframework; device and simulator).
- Track native binary size per ABI as a budget with a regression check.
- Pin dependency versions and record licenses and build flags in DECISIONS.md.
- Verify that engine results are identical (within documented tolerances) across host, Android, and iOS builds.

### 1.6 Legacy and Reference Code

- Existing Python or Termux code is retained only as a reference oracle for validating engine output. It is not shipped, and the Flutter app must not depend on it.
- Document in DECISIONS.md which behaviors are validated against the oracle and which have been intentionally changed.

## 2. Professional Camera System

Implement real hardware-level control over:

- ISO
- Shutter speed and exposure duration
- Exposure compensation
- Aperture, where physically supported
- Manual focus and focus distance
- Autofocus modes
- Focus and exposure tracking
- White balance
- Color temperature and tint
- Exposure metering
- AE, AF, and AWB locks
- Flash and torch
- Optical and digital zoom
- Physical camera and lens selection
- Optical and electronic stabilization

Allow each parameter to operate independently in automatic or manual mode where hardware APIs permit.

Provide precise adjustment controls, configurable increments, manual value entry, presets, and reset options.

## 3. Photography Modes

Implement:

- Single-shot photography
- Burst photography
- Continuous shooting
- Exposure bracketing
- Focus bracketing
- ISO bracketing
- White balance bracketing
- HDR photography
- Exposure fusion
- Panorama
- HDR panorama
- Focus stacking
- Pixel-shift or super-resolution capture, where technically possible
- Multi-frame noise reduction
- Long exposure
- Light-trail photography
- Interval shooting
- Time-lapse

Support custom capture sequences that combine multiple supported capture parameters.

## 4. Image Capture Formats

Support hardware capture and software encoding, as applicable:

- JPEG
- PNG
- HEIF/HEIC
- TIFF
- RAW/DNG
- RAW + JPEG
- RAW + HEIF
- Apple ProRAW
- AVIF
- OpenEXR
- Radiance HDR
- JPEG XL, where appropriate encoders and decoders are available

Expose supported:

- Resolutions
- Aspect ratios
- Compression levels
- Bit depths
- Color spaces
- Transfer functions
- Chroma subsampling
- Lossless and lossy encoding options

Clearly distinguish native camera capture formats from formats produced through subsequent conversion.

## 5. Professional Video System

Support hardware-dependent video recording capabilities:

- H.264/AVC
- H.265/HEVC
- AV1
- Apple ProRes
- RAW video, where supported by camera APIs

Provide recording controls for:

- Resolution
- Frame rate
- Bitrate
- Constant and variable bitrate
- GOP configuration and keyframe interval, where supported
- Codec profiles and levels
- Bit depth
- Chroma subsampling
- SDR and HDR
- HLG and PQ
- Supported Log profiles
- Color primaries
- Shutter angle
- Shutter speed
- Video stabilization
- Slow-motion recording
- Recording orientation
- Anamorphic preview desqueeze
- Audio input selection
- Microphone gain
- Audio codec
- Sample rate
- Audio channels
- Audio bitrate

Support applicable containers, including MP4, MOV, and MKV.

Validate complete recording configurations rather than treating each setting as independently compatible.

## 6. Professional Monitoring Tools

Implement real-time monitoring overlays:

- RGB histogram
- Luminance histogram
- Waveform monitor
- RGB parade
- Vectorscope
- False color
- Configurable zebra patterns
- Focus peaking
- Focus magnification
- Highlight clipping indicators
- Shadow clipping indicators
- Exposure meter
- Electronic level
- Horizon indicator
- Composition grids
- Frame guides
- Safe-area overlays
- Preview LUTs
- Audio level meters
- Remaining recording time
- Battery, storage, and thermal indicators

Ensure overlays are not embedded in captured media unless explicitly requested.

Monitoring tools must correctly respect the selected color space, transfer function, and signal range.

## 7. Device Capability Detection

Create a dynamic hardware capability registry.

Detect:

- Available physical and logical cameras
- Sensor characteristics exposed by the platform
- Supported exposure ranges
- Available resolutions
- Supported focus modes
- RAW capabilities
- Supported codecs
- Supported frame rates
- Encoder limitations
- Available bit depths
- HDR and Log capabilities
- Stabilization modes
- Supported camera stream combinations
- Thermal and memory constraints

Use capability-driven UI rendering.

Disable unsupported settings with explanatory messages. Never pretend that unsupported controls work or silently downgrade the requested capture quality.

## 8. RAW Processing Engine

Implement a high-quality RAW development pipeline:

- RAW decoding
- Black-level correction
- White-level normalization
- Bad-pixel correction
- Demosaicing
- White balance
- Highlight recovery
- Camera color profile transformation
- Lens shading correction
- Chromatic aberration correction
- Lens distortion correction
- Noise reduction
- Exposure adjustment
- Color management

Support appropriate RAW formats from mobile devices and DSLR or mirrorless cameras.

Use LibRaw or other validated RAW-processing libraries where appropriate.

Preserve original RAW files, sensor metadata, and scene-linear data.

## 9. Image Alignment

Support imperfect handheld photography as a fundamental requirement.

Implement selectable alignment methods:

- Phase correlation
- ECC registration
- Feature-based alignment
- ORB
- AKAZE
- SIFT, where available
- Affine transformation
- Homography
- Optical flow
- Dense optical flow
- Mesh-based local warping

Provide robust estimation, outlier rejection, multiscale alignment, and automatic algorithm selection.

Account for:

- Camera shake
- Rotation
- Translation
- Perspective differences
- Lens distortion
- Local parallax
- Moving objects
- Unequal exposures
- Partial frame overlap

Avoid introducing excessive distortion or destroying image detail during alignment.

## 10. Multi-Image Merging Engine

Do not restrict image processing to HDR merging.

Provide selectable merging methods:

- Radiance-based HDR reconstruction
- Exposure fusion
- Mertens exposure fusion
- Weighted averaging
- Arithmetic mean
- Median merging
- Additive blending
- Maximum-value merging
- Minimum-value merging
- Sigma-clipped averaging
- Robust statistical merging
- Multi-frame noise reduction
- Focus stacking
- Computational long exposure
- Super-resolution, where feasible
- Custom weighted merging

For each method, expose applicable parameters and clearly document its mathematical behavior, use cases, and limitations.

Distinguish exposure-normalized scene-linear operations from display-referred blending.

Do not silently normalize, clip, or tone-map additive results.

## 11. HDR Processing

Implement:

- Scene-linear radiance reconstruction
- Automatic exposure normalization
- Unequal exposure interval support
- Camera-response estimation for suitable non-RAW inputs
- Exposure weighting
- Highlight recovery
- Shadow recovery
- Noise-aware weighting
- Local and global deghosting
- Moving-object rejection
- Reference-frame selection
- Saturation-aware merging
- Dynamic-range estimation

Preserve high dynamic range internally.

Use floating-point processing where necessary. Avoid premature conversion to integer formats or display-referred color spaces.

Do not silently convert HDR results to SDR.

## 12. Panorama Stitching

Implement a robust panorama engine featuring:

- Automatic feature detection and matching
- Camera parameter estimation
- Bundle adjustment
- Focal-length estimation
- Lens distortion correction
- Cylindrical projection
- Spherical projection
- Equirectangular projection
- Rectilinear projection
- Exposure compensation
- White balance compensation
- Seam optimization
- Multiband blending
- Local parallax correction
- Ghost reduction
- Automatic cropping
- Transparent boundary preservation

Support:

- Horizontal panoramas
- Vertical panoramas
- Multi-row panoramas
- 360-degree panoramas
- HDR panoramas
- Mixed exposure groups
- Handheld panoramas

Allow manual correction of image placement, control points, seams, projection, and cropping.

## 13. Per-Angle and Per-Image Processing

Every panorama angle and exposure bracket group must have independently configurable processing settings.

Allow:

- Individual alignment algorithm selection
- Individual merging algorithm selection
- Per-angle exposure correction
- Per-image exposure correction
- Reference-frame selection
- Image exclusion
- Image replacement
- Manual weights
- Crop adjustment
- Noise reduction
- Deghosting
- Local processing masks
- Individual angle reprocessing

Support global defaults with per-angle and per-image overrides.

## 14. Processing Workflow

Provide independently executable processing stages:

1. Import or capture
2. Metadata analysis
3. Image grouping
4. RAW preparation
5. Alignment
6. Merging
7. Noise reduction
8. Panorama registration
9. Seam optimization
10. Stitching and blending
11. Color development
12. Tone mapping
13. Export

Allow users to execute, rerun, skip, cancel, or resume applicable stages individually.

Track dependencies and invalidate only affected downstream results when settings change.

Cache intermediate results to avoid unnecessary recalculation.

## 15. Image Development and Editing

Implement non-destructive editing controls:

- Exposure
- Contrast
- Highlights
- Shadows
- Whites
- Blacks
- White balance
- Temperature
- Tint
- Saturation
- Vibrance
- RGB curves
- Levels
- Color wheels
- HSL adjustments
- Local contrast
- Clarity
- Texture
- Dehaze
- Sharpening
- Luminance noise reduction
- Chrominance noise reduction
- Lens correction
- Cropping
- Rotation
- Perspective correction
- Vignetting
- Local masks
- Gradient masks
- Brush-based adjustments

Support processing presets, parameter copying, undo and redo, and adjustment version history.

## 16. Tone Mapping and Color Management

Provide multiple tone-mapping methods, including appropriate implementations of:

- Reinhard
- Drago
- Durand
- Filmic curves
- ACES-inspired display transforms
- Local tone mapping

Support:

- Scene-linear processing
- sRGB
- Display P3
- Adobe RGB
- Rec.709
- Rec.2020
- ACEScg
- ICC color profiles
- HLG
- PQ
- LUT import and application

Clearly distinguish working color spaces, output color spaces, and preview transformations.

Preview tone mapping must not modify the underlying HDR source.

## 17. Professional Image Viewer

Implement a full-screen image viewer featuring:

- Pinch-to-zoom
- Pan
- Fit-to-screen
- Actual-pixel viewing
- Exposure preview adjustment
- HDR-aware display
- Histogram
- Focus inspection
- Pixel-value inspection
- Metadata inspection
- Individual color-channel viewing
- Clipping indicators
- Before-and-after comparison
- Side-by-side comparison
- Split-view comparison
- Synchronized zoom and panning

Allow comparison of original frames, intermediate results, and final outputs.

## 18. File Management

Implement a complete file manager:

- Folder creation and navigation
- Rename
- Copy
- Move
- Duplicate
- Delete
- Recycle bin and restoration where feasible
- Multi-selection
- Batch operations
- Search
- Filtering
- Sorting
- Drag-and-drop where supported
- File conflict resolution
- Checksum verification
- Duplicate detection
- Storage analysis

Support internal storage, external storage, SD cards, USB devices, system file providers, and photo libraries where permitted.

Respect platform sandboxing and storage permissions.

Do not request unnecessary broad storage access.

## 19. Media Library

Create an indexed media catalog supporting:

- Grid, list, thumbnail, and filmstrip views
- Albums and collections
- Smart collections
- Favorites
- Ratings
- Tags
- Color labels
- Search
- Metadata filters
- RAW and HDR previews
- Video playback
- Thumbnail caching
- Virtualized media lists
- Incremental indexing

Use a reliable local database such as SQLite.

Keep source files and catalog records synchronized while handling missing, renamed, or relocated files.

## 20. Metadata Management

Support inspection, preservation, and appropriate editing of:

- EXIF
- XMP
- IPTC
- GPS metadata
- Camera and lens information
- Exposure settings
- Capture timestamps
- Orientation
- Bracket information
- Codec information
- Color profile
- Bit depth
- Processing history

Support XMP sidecars and batch metadata operations.

Avoid destructive modification of original RAW files.

## 21. Project Management

Each project must maintain:

- Original source media
- Imported assets
- Capture sequences
- Exposure bracket groups
- Panorama angle groups
- Processing parameters
- Intermediate results
- Final outputs
- Project notes
- Version history
- Processing history
- Dependencies
- Export configurations

Support managed and referenced files.

Provide project duplication, archiving, restoration, relocation, and source-file relinking.

Never overwrite original files without explicit authorization.

## 22. Import and Export

Support:

- Files and folders
- Camera roll
- Native file pickers
- System share sheets
- External storage
- Batch imports
- Project archives
- Batch exports
- Export presets
- Custom naming patterns
- Configurable destinations
- Metadata preservation or removal
- Output resizing and compression

Provide separate export options for:

- Scene-linear HDR
- Tone-mapped SDR
- HDR display-referred output
- Original RAW assets
- High-bit-depth intermediate files
- Web-ready images
- Archival formats

Never silently downgrade the requested output format.

## 23. Backup and Recovery

Implement:

- Automatic project saving
- Crash recovery
- Interrupted-job recovery
- Incremental local backups
- Project archives
- Backup verification
- External storage backups
- Optional cloud synchronization
- Synchronization conflict management

Cloud services must remain optional.

## 24. Performance and Resource Management

Optimize for mobile devices with limited resources.

Implement:

- GPU acceleration where beneficial
- Tiled image processing
- Memory-mapped files where supported
- Streaming image operations
- Multiresolution pyramids
- Bounded worker pools
- Background processing
- Asynchronous operations
- Intermediate-result caching
- Configurable memory budgets
- Storage-backed processing
- Cancellation tokens
- Thermal monitoring

Do not unnecessarily load all full-resolution frames into memory.

Do not silently reduce output resolution to satisfy memory constraints. Use alternative processing strategies or request user approval when a quality compromise is unavoidable.

## 25. Background Task Management

Provide a centralized processing queue.

Display:

- Current processing stage
- Per-image progress
- Overall progress
- Elapsed time
- Estimated remaining time
- CPU usage where available
- GPU usage where available
- Memory consumption
- Temporary storage usage
- Detailed logs
- Warnings and errors

Support cancellation, retry, prioritization, and resumable processing.

## 26. User Interface and Experience

Create a cohesive professional interface organized around:

- Camera
- Library
- Files
- Projects
- Processing
- Editor
- Task Queue
- Settings

Use adaptive layouts for phones and tablets.

Provide basic and advanced modes.

Include contextual explanations, meaningful tooltips, sensible defaults, and discoverable controls.

Avoid unnecessary visual clutter, decorative interface elements, and redundant text.

Every interactive control must perform a real function.

## 27. Platform Integration

For Android, use appropriate native APIs such as:

- Camera2
- CameraX
- MediaCodec
- MediaMuxer
- MediaStore
- Storage Access Framework
- Vulkan or other supported compute APIs

For iOS, use appropriate native frameworks such as:

- AVFoundation
- VideoToolbox
- Core Media
- Core Image
- Metal
- PhotoKit
- Files integration

Use Flutter platform channels, FFI, or native plugins where appropriate.

Select implementations according to actual platform support and technical requirements.

## 28. Testing and Quality Assurance

Create comprehensive tests covering:

- Camera capability detection
- Camera parameter validation
- RAW decoding
- Exposure normalization
- Image alignment
- HDR reconstruction
- Alternative merging methods
- Panorama stitching
- Metadata preservation
- Color-space conversion
- File operations
- Project persistence
- Crash recovery
- Memory management
- UI behavior

Build a representative regression dataset containing:

- Tripod captures
- Imperfect handheld brackets
- Moving subjects
- Low-light scenes
- High-contrast scenes
- Unequal exposure intervals
- Partial overlap
- Perspective changes
- Multiple RAW formats
- Large panoramas

Measure output quality using appropriate objective metrics and visual inspection.

Do not treat successful compilation as proof of imaging correctness.

## 29. Development Workflow

Begin with a comprehensive repository audit.

Produce a feature inventory identifying:

- Implemented features
- Partially implemented features
- Missing features
- Technical limitations
- Architectural problems
- Platform-specific constraints
- Testing gaps

Create a phased implementation roadmap with dependencies and acceptance criteria.

Maintain:

- README.md
- AGENTS.md
- SPECIFICATION.md
- ARCHITECTURE.md
- ROADMAP.md
- PROGRESS.md
- DECISIONS.md
- TESTING.md

Implement features incrementally, validate each phase, and commit logically related changes.

Use official documentation and current stable dependencies. Avoid unnecessary dependencies and speculative abstractions.

Distinguish verified functionality from functionality that still requires physical-device testing.

## 30. Calibration and Astro Stacking

### 30.1 Calibration Frame Library [H]

- Store dark, bias, and flat frames per device, camera, lens, ISO, exposure time, and sensor temperature where available.
- Build master frames by sigma-clipped averaging of at least N user-selected frames (default N = 16), saved as scene-linear 32-bit float files.
- Match calibration frames to lights automatically by ISO, exposure time, and temperature tolerance. Show the match and the tolerance used. If no acceptable match exists, report it. Do not substitute silently.
- Apply in this order: bias, dark, flat. Record every master frame used in the processing history.
- Generate a per-device hot/dead pixel map from darks and feed it to bad-pixel correction in the RAW pipeline.
- Acceptance: calibrated synthetic frames with known injected hot pixels and vignetting recover the ground truth within a documented tolerance.

### 30.2 Astro Stacking [H]

- Star detection and alignment by asterism or triangle matching, independent of the general feature-based aligners.
- Rotation-tolerant alignment for long sessions (field rotation).
- Pixel rejection: sigma clipping, winsorized sigma clipping, and linear-fit clipping, with per-method parameters.
- Satellite and aircraft trail rejection via rejection maps. Maps must be viewable.
- Bayer drizzle integration with configurable drop shrink and output scale.
- Background gradient extraction with user-placed samples and a visible model preview.
- Stretch preview must be display-only. Stacked data remains linear and unstretched.
- Acceptance: stacking a synthetic star-field set with injected trails and noise improves SNR by the theoretical sqrt(N) within a stated margin, and trail pixels are rejected.

### 30.3 Camera Color Profile Creation [H]

- Build a camera profile (DCP and/or ICC) from a photographed ColorChecker target: target detection, patch sampling, matrix and optional LUT fit, and reported delta-E per patch.
- Profiles are stored per camera and illuminant, and selectable in the RAW pipeline.

## 31. Capture Automation

### 31.1 Intervalometer with Exposure Ramping [D]

- Parameters: interval, frame count or duration, start/stop time, ramp curve, maximum EV change per frame, and priority (shutter, ISO, or aperture where supported).
- Ramp modes: fixed, auto-metered (holy-grail), and user-defined keyframes.
- Log the actual exposure parameters applied to every frame. Report frames where the hardware could not match the request.
- Deflicker in post: per-frame luminance normalization with a visible correction graph. Raw frames are never modified.
- Interval drift must be measured and logged. The capture engine must stay within a documented tolerance across a 2-hour test.

### 31.2 Gyro-Guided Panorama Capture [D]

- Use gyroscope and rotation-vector sensors for yaw, pitch, and roll tracking.
- Overlay a target grid sized from the lens field of view and a configurable overlap (default 30%).
- Auto-trigger or guide each shot when the device enters the target cell within a stable-motion threshold.
- Support single row, multi-row, vertical, and 360-degree layouts, including zenith and nadir rows.
- Warn on excessive roll, translation (parallax), or motion blur risk based on current shutter speed.
- Store per-shot orientation in project metadata and pass it to the stitcher as an initial camera estimate.
- Nodal-point calibration: let the user record the lens-to-pivot offset for a given device and rig, and surface it in parallax warnings.

### 31.3 Remote Triggers [D]

- Volume-key shutter, Bluetooth HID remotes, and self-timer with configurable delay.
- Watch remote (Wear OS and watchOS) with live preview, shutter, and mode switching, where platform APIs permit.

### 31.4 Tethering [D]

- Android: PTP over USB host for supported cameras. Vendor Wi-Fi protocols are optional plugins.
- iOS: document actual platform support. Do not list unsupported paths.
- Publish a support matrix (camera model, transport, features verified). Only list combinations that have been tested on hardware.
- Features when tethered: remote capture, parameter control the camera exposes, live view if available, and direct transfer into a project.

### 31.5 Live Merge Preview [D]

- During bracketing, show a low-resolution exposure-fusion preview of captured frames so far.
- Label it clearly as a preview. It is never saved as an output and never alters source frames.

### 31.6 Simultaneous Multi-Camera Capture [D]

- Where Camera2 multi-camera or AVCaptureMultiCamSession is supported, capture from two lenses at once.
- Capture timestamps must be recorded per stream. Report sync error where it can be measured.

## 32. Analysis and Culling

### 32.1 Automatic Grouping [H]

- Detect bracket sets and bursts from capture time gaps, EXIF exposure variation, focus distance, and image similarity.
- Present proposed groups with the criteria that triggered them. The user can merge, split, or reassign.

### 32.2 Frame Quality Scoring [H]

- Per frame: sharpness (Laplacian variance and gradient energy), estimated motion blur, highlight and shadow clipping percentage, estimated noise, and SNR.
- Use scores to suggest a reference frame and to flag weak frames. Never delete or exclude automatically. The user decides.
- Show numeric values, not just a rating.

### 32.3 Stack Quality Report [H]

- Per frame: alignment residual, inlier ratio, transform magnitude, rejected pixel percentage.
- Per result: estimated SNR gain, deghost map, and dynamic-range estimate.
- Exportable as JSON and viewable in the app. Attached to the processing history.

## 33. Editing Additions

### 33.1 Lens Profiles [H]

- Integrate a lens correction database (e.g. Lensfun) and match by EXIF camera and lens.
- Correct distortion, vignetting, and transverse chromatic aberration. Allow manual profile selection and override.
- Record the profile and database version in processing history. Document the database license.

### 33.2 Automatic Upright [H]

- Line detection and estimation of level, vertical, or full perspective correction.
- Strength slider, mode selection, and a visible before/after.

### 33.3 On-Device Segmentation Masks [D]

- Subject, sky, and person masks using bundled, licensed models. They must run offline.
- Output soft masks that are editable with brush, gradient, and boolean operations.
- The model name and version are recorded in project history.

### 33.4 Healing and Clone [H]

- Patch-based spot removal, healing, and clone, stored as non-destructive stroke records.
- Multi-frame removal: remove moving subjects by sourcing pixels from other aligned frames in a group.

### 33.5 Film Emulation [H]

- LUT plus grain (size, roughness, amount) and halation (radius, strength, threshold) controls.
- Grain must be seeded for reproducibility.

### 33.6 Virtual Copies and Snapshots [H]

- Multiple edit versions per image without duplicating the source.
- Named snapshots with restore, compare, and copy of settings between versions.

### 33.7 Optional ML Modules [D]

- ML denoise and super-resolution packaged as optional modules, off by default.
- Document whether each is deterministic. Where it isn't, record seed and model version.
- Outputs from ML modules are marked as such in metadata and processing history.
- Never applied to source files. Never silently substituted for a classical method.

## 34. Output and Delivery Additions

### 34.1 Gain-Map HDR Export [D]

- Export a base SDR rendition plus a gain map from a scene-linear source. Support Ultra HDR JPEG, and ISO 21496-1 gain maps in HEIC or AVIF where an encoder is available.
- Parameters: gain map scale, minimum and maximum content boost, HDR capacity range, and base rendition tone-mapping method.
- Verify display on at least one Android and one iOS device. Report in the export dialog if the selected container has no available encoder. Never substitute another format.

### 34.2 Merged Linear DNG [H]

- Write merged or stacked results as scene-linear DNG with correct color matrices, white balance, and baseline exposure tags.
- Acceptance: the file opens in LibRaw and a reference DNG validator without errors, and pixel values round-trip within tolerance.

### 34.3 Multi-Layer OpenEXR [H]

- Export per-exposure or per-angle layers with named channels and metadata (exposure, alignment transform, source file hash).
- Optional extra layers: deghost map, weight map, alignment residual.

### 34.4 Panorama Delivery [H]

- Write GPano XMP metadata on equirectangular outputs and validate the 2:1 aspect ratio.
- Built-in interactive 360 viewer.
- Tiled deep-zoom export for gigapixel panoramas, with tile size and format options.

### 34.5 Provenance and Privacy [H]

- Optional C2PA content credentials on export, with user-controlled signing identity.
- Metadata scrub presets (remove GPS only, remove personal data, remove all) applied on share and export. The default preset is user-configurable.

## 35. Pipeline and Infrastructure

### 35.1 Recipe Format [H]

- A versioned, human-readable JSON recipe describes inputs (with content hashes), stages, per-stage parameters, per-angle and per-image overrides, and the engine version.
- Re-running a recipe on identical inputs with the same engine version must produce bit-identical output where the algorithms are deterministic. Otherwise document the tolerance.

### 35.2 Headless Harness [H]

- A desktop CLI built from the same C++ engine that executes recipes without the UI.
- Used for regression tests, CI, and quality metrics. It is not a user-facing mode.

### 35.3 Companion Offload [D]

- Optional: send jobs from phone to a desktop build of the engine over the local network.
- Authenticated and encrypted, opt-in per device, local network only. Transfer results with checksum verification.
- Show where each job ran. Never offload silently.

### 35.4 Plugin API [H]

- Alignment, merge, and tone-mapping algorithms can be registered through the C ABI with a capability descriptor (parameters, ranges, input/output types, linear or display-referred).
- The UI builds parameter controls from the descriptor.
- Plugins declare required permissions. The app displays them.

### 35.5 System Integration [D]

- Android: respond to still-image and video capture intents, quick settings tile, home widget, and share target for import.
- iOS: share extension and Files integration.

### 35.6 Device Capability Report [D]

- Export the capability registry (cameras, formats, codecs, limits, tested status) as JSON for sharing and regression comparison across devices and OS versions.

### 35.7 NAS and Sync-Friendly Storage [H]

- Export to WebDAV and SMB destinations, with resume and checksum verification.
- Project folder layout must be safe for file-sync tools: atomic writes, no lock files left behind, and conflict-detectable project manifests.

## 36. Acceptance Gate for Sections 30-35

- Each feature has at least one automated test on the host harness, or a documented manual device test with device, OS, and result recorded in TESTING.md.
- [D] features stay marked unverified in PROGRESS.md until validated on hardware.
- No feature is described as complete based on successful compilation.

## 37. Non-Negotiable Requirements

- Preserve original source files.
- Prioritize output quality.
- Support imperfect handheld capture.
- Preserve RAW and scene-linear HDR data.
- Support multiple merging algorithms, not only HDR.
- Allow independent processing per angle and per image.
- Make every applicable processing stage individually executable.
- Never silently downgrade output quality.
- Never simulate unsupported camera capabilities.
- Maintain non-destructive workflows.
- Ensure reproducible processing.
- Provide clear diagnostics and recovery options.
- Keep core functionality available offline.
- Validate all implemented features.

The final application should function as an extensible professional imaging platform, from initial camera capture through digital asset management, computational image processing, editing, and final delivery.

## Target System Architecture

```mermaid
flowchart TD
    A[Professional Camera] --> C[Media Library]
    B[File Manager] --> C
    C --> D[Project Manager]
    D --> E[Processing Queue]
    E --> F[RAW Development]
    F --> G[Image Alignment]
    G --> H[Multi-Image Merging]
    H --> I[Panorama Stitching]
    H --> J[Image Editor]
    I --> J
    J --> K[Export Engine]
    D --> L[Backup and Recovery]
```

Treat this as the master specification rather than attempting every feature in a single development pass. Hardware-dependent features require capability detection and physical-device validation, particularly on Android and iOS.

### Unified development controls (approved design)

Capture ISO, shutter, compensation and exposure brackets remain hardware controls. Source-photo development, angle radiance correction and final display development are separate scopes accessible from Develop. Exposure normalization and overlap matching are technical operations, not artistic controls. Persist the display recipe independently of the merge cache; display changes must only regenerate preview/export derivatives, not modify scene-linear masters or EXR. Per-angle radiance gains must be applied before overlap matching and blending, with explicit invalidation of affected merge/stitch results. Temporary viewing offsets are not saved or exported. The developed PNG and default TIFF use the saved recipe and synchronized tone operator. Original render masters remain unchanged. Preserve legacy exposure settings on migration without applying them twice. Advanced color/detail/geometry controls remain source-level until implemented at appropriate developed-result scopes; live GPU previews and accurate native pre-merge proofs require separate validation.

### Resource-efficient, non-destructive execution

All adjustments must preserve original media; temporary inspection controls are never serialized into the output recipe. Persistent adjustments are saved and reproducible and invalidate only dependent stages. Full-resolution native rendering quality and float precision must not be reduced to save resources. Use adaptive/bounded inspection proofs, clearly mark approximate measurements, and retain explicit full-resolution inspection. Skip mathematically unnecessary multiband operations using verified warped masks, not assumed geometry. Prefer reuse, bounded working sets, cancellation at safe boundaries, and low-overhead status updates. Measure actual CPU, GPU, RAM, storage, thermal and battery usage on representative devices before claiming performance improvement. Hardware acceleration is optional and must produce verified output, never silently lower quality or substitute unsupported controls.

### GPU inspection backend

A renderer-dependent fragment shader may use a bounded signed-log scene-linear inspection texture for live exposure changes without CPU encoding per gesture. A shader draft is transient, explicitly labeled, and never used for export or final quality measurements. Reinhard, filmic, ACES-inspired and SDR exposure inspection can use the shader; spatial/global-analysis operators, LUTs, diagnostics and full-detail inspection remain on the verified native path. Release renders the regular native proof. Hardware execution and device performance must be verified; CPU/native fallback remains available. Do not lower merge/stitch precision to fit mobile GPU capabilities. Vulkan/Metal native computational kernels are a separate stage of development.

### Approved development priority (2026-12-18)

Native Vulkan/Metal compute has resumed for selected stack modes. The existing transient GPU inspection remains supported. Prioritize CPU-based handheld HDR alignment and deghosting, followed by depth-aware parallax and guided lateral capture. Preserve scene-linear float32 masters, original files, non-destructive recipes and OpenCV 5.1. Independent Android/iOS CI must publish successful main builds as platform-specific prereleases while retaining build artifacts. Device validation remains mandatory for hardware and image-quality claims. See `handoff.md` for current implementation status; this specification remains the target rather than a claim of completion.
