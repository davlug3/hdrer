# HDRer — Professional Imaging Platform Specification

Status: Target specification and implementation roadmap requirements. Features listed here are not claims of existing implementation. Follow repository AGENTS.md; retain the Python/Termux reference implementation, C++17 versioned C ABI, OpenCV 5.x baseline, and personal deployment constraints.

## Role and Objective

Act as a senior software architect, computational photography engineer, imaging specialist, and mobile application developer.

Upgrade HDRer into a complete, professional-grade imaging application for Android and iOS, using Flutter with native platform integrations where necessary.

The application must combine professional camera controls, digital asset management, RAW processing, computational photography, HDR merging, panorama stitching, image editing, video recording, and project management into a unified workspace.

Prioritize output quality, reliability, technical accuracy, performance, extensibility, and usability.

## 1. Architectural Requirements

- Audit the existing repository before making changes.
- Preserve working functionality and existing project compatibility.
- Follow existing AGENTS.md instructions.
- Use modular, maintainable, strongly typed architecture.
- Separate UI, domain logic, storage, native camera services, and image-processing engines.
- Use native implementations when Flutter abstractions introduce technical limitations.
- Keep processing engines independent of the user interface.
- Research appropriate algorithms and use maintained libraries.
- Avoid placeholder functionality and simulated hardware capabilities.
- Support offline operation.
- Maintain comprehensive technical documentation.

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
- ARCHITECTURE.md
- ROADMAP.md
- PROGRESS.md
- DECISIONS.md
- TESTING.md

Implement features incrementally, validate each phase, and commit logically related changes.

Use official documentation and current stable dependencies. Avoid unnecessary dependencies and speculative abstractions.

Distinguish verified functionality from functionality that still requires physical-device testing.

## 30. Non-Negotiable Requirements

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
