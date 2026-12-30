// Internal project helpers. Included inside project.cpp's private namespace.
#ifdef HDRER_WITH_LIBRAW
struct RawProfile {
  float wb[4]{}, rgb[3][4]{};
  std::string camera_color;
  unsigned white = 0, limit = 0;
  hdrer::RawSensorProfile sensor;
  std::string format;
  bool xtrans = false;
  void read(LibRaw &decoder) {
    auto &d = decoder.imgdata;
    const char *unpack = decoder.unpack_function_name();
    require(unpack && d.idata.raw_count == 1 && d.idata.colors == 3 &&
            !d.idata.is_foveon);
    const auto maker = d.idata.maker_index;
    const std::string codec(unpack);
    xtrans = d.idata.filters == LIBRAW_XTRANS;
    if(!(d.idata.filters > 1000 || xtrans))throw Failure("Unsupported non-Bayer/non-X-Trans sensor layout");
    // Retain the original DNG/NEF cache identifiers. Gate new formats by
    // decoder and sensor layout even for extensionless project copies.
    if (d.idata.dng_version && !xtrans)
      format = "1";
    else if (!d.idata.dng_version && !xtrans && codec == "nikon_load_raw()")
      format = "0";
    else if (!d.idata.dng_version && !xtrans &&
             maker == LIBRAW_CAMERAMAKER_Canon &&
             codec == "lossless_jpeg_load_raw()")
      format = "CR2";
    else if (!xtrans && maker == LIBRAW_CAMERAMAKER_Canon &&
             codec == "crxLoadRaw()")
      format = "CR3";
    else if (!xtrans && maker == LIBRAW_CAMERAMAKER_Sony &&
             (codec == "sony_arw2_load_raw()" ||
              codec == "sony_arw_load_raw()"))
      format = "ARW";
    else if (xtrans && !d.idata.dng_version &&
             maker == LIBRAW_CAMERAMAKER_Fujifilm &&
             codec == "fuji_compressed_load_raw()")
      format = "RAF";
    else
      format = "CFA-" + std::to_string(maker) + "-" + std::to_string(d.idata.filters) + "-" + codec;
    auto &s = d.sizes;
    require(s.width && s.height && s.raw_width <= 32766 &&
            s.raw_height <= 32766 &&
            uint64_t(s.raw_width) * s.raw_height <= 100000000 &&
            s.width + s.left_margin <= s.raw_width &&
            s.height + s.top_margin <= s.raw_height &&
            (s.flip == 0 || s.flip == 3 || s.flip == 5 || s.flip == 6) &&
            s.pixel_aspect == 1);
    white = d.color.maximum;
    limit = white;
    for (unsigned x : d.color.linear_max)
      if (x && x < limit)
        limit = x;
    require(white > 0 && white <= 65535);
    const bool camera_wb = std::isfinite(d.color.cam_mul[0]) && d.color.cam_mul[0]>0 &&
        std::isfinite(d.color.cam_mul[1]) && d.color.cam_mul[1]>0 &&
        std::isfinite(d.color.cam_mul[2]) && d.color.cam_mul[2]>0;
    // Keep LibRaw's sensor-domain black/white calibration alongside the
    // project. dcraw_process() remains the single black-subtraction owner;
    // the native pipeline must not subtract these levels a second time.
    sensor.channel_count = 4;
    for (int i = 0; i < 4; ++i) {
      sensor.black_level[i] = float(d.color.black + d.color.cblack[i]);
      const unsigned channel_white =
          d.color.linear_max[i] &&
                  d.color.linear_max[i] > sensor.black_level[i] &&
                  d.color.linear_max[i] < white
              ? d.color.linear_max[i] : white;
      sensor.white_level[i] = float(channel_white);
    }
    if (d.color.cblack[4] && d.color.cblack[5]) {
      const uint64_t pattern_size =
          uint64_t(d.color.cblack[4]) * d.color.cblack[5];
      require(pattern_size <= 4096);
      sensor.black_pattern_rows = d.color.cblack[4];
      sensor.black_pattern_columns = d.color.cblack[5];
      sensor.black_pattern.reserve(size_t(pattern_size));
      for (size_t i = 0; i < size_t(pattern_size); ++i)
        sensor.black_pattern.push_back(float(d.color.cblack[6 + i]));
    }
    require(sensor.valid());
    for (int i = 0; i < 3; i++) {
      wb[i] = camera_wb ? d.color.cam_mul[i]/d.color.cam_mul[1] : d.color.pre_mul[i]/d.color.pre_mul[1];
      require(std::isfinite(wb[i]) && wb[i] > 0);
      double sum = 0;
      for (int j = 0; j < 3; j++) {
        rgb[i][j] = d.color.rgb_cam[i][j];
        sum += std::abs(rgb[i][j]);
      }
      require(std::isfinite(sum) && sum > 0 && sum < 100);
    }
    wb[3] = camera_wb && std::isfinite(d.color.cam_mul[3]) && d.color.cam_mul[3]>0 ? d.color.cam_mul[3]/d.color.cam_mul[1] : wb[1];
    // CCT camera-color record derived from LibRaw's calibrated
    // camera->sRGB matrix: XYZ->camera reference matrix (D65 illuminant)
    // plus white-balance gains at 6500 K. Stored per project and verified
    // across frames; rendered pixels are unchanged (LibRaw still owns
    // development color conversion).
    camera_color = "unavailable";
    try {
      hdrer::display::Mat cam_to_srgb{};
      for (int i = 0; i < 3; ++i)
        for (int j = 0; j < 3; ++j) cam_to_srgb[i][j] = rgb[i][j];
      const auto cam_to_xyz =
          hdrer::display::mul(hdrer::display::xyz(hdrer::display::spaces[0]), cam_to_srgb);
      hdrer::camera_color::Profile prof;
      prof.color_matrix1 = hdrer::display::inverse(cam_to_xyz);
      prof.has_matrix1 = true;
      prof.illuminant1_xy = {0.3127, 0.3290};
      hdrer::display::RGB gains{};
      if (hdrer::camera_color::white_balance_gains(prof, 6500.0, gains)) {
        std::ostringstream out;
        out << std::setprecision(9);
        for (const auto& row : prof.color_matrix1)
          for (double v : row) out << v << " ";
        out << "| " << gains[0] << " " << gains[1] << " " << gains[2];
        camera_color = out.str();
      }
    } catch (...) {
      camera_color = "unavailable";
    }
  }
  std::string key_prefix(bool legacy = false) const {
    std::ostringstream out;
    out << (xtrans ? (legacy ? "XTRANS1 " : "XTRANS2 ") :
                     (legacy ? "BAYER1 " : "BAYER2 ")) << LibRaw::version() << " "
        << white << " " << limit << " " << format;
    return out.str();
  }
  std::string key() const {
    std::ostringstream out;
    out << key_prefix() << std::setprecision(9);
    for (auto &row : rgb)
      for (auto x : row)
        out << " " << x;
    return out.str();
  }
  bool matches_legacy(const std::string &stored) const {
    const auto prefix = key_prefix(true);
    if (stored.compare(0, prefix.size() + 1, prefix + " ") != 0)
      return false;
    std::istringstream values(stored.substr(prefix.size()));
    for (int i = 0; i < 4; ++i) {
      float x = 0;
      if (!(values >> x) || !std::isfinite(x) || x <= 0)
        return false;
    }
    std::string matrix;
    std::getline(values, matrix);
    return matrix == key().substr(key_prefix().size());
  }
  std::string white_balance() const {
    std::ostringstream out;
    out << std::setprecision(9);
    for (float x : wb) out << x << " ";
    return out.str();
  }
  std::string sensor_key() const {
    return hdrer::serialize_sensor_profile(sensor);
  }
  // Accept v1 records written by earlier builds: they carry the same
  // black/white/noise/pattern fields but no lens-shading grid.
  bool matches_sensor_key(const std::string &stored) const {
    if (stored == sensor_key()) return true;
    hdrer::RawSensorProfile parsed;
    if (!hdrer::parse_sensor_profile(stored, parsed)) return false;
    parsed.lens_shading_rows = sensor.lens_shading_rows;
    parsed.lens_shading_columns = sensor.lens_shading_columns;
    parsed.lens_shading_gain = sensor.lens_shading_gain;
    return hdrer::serialize_sensor_profile(parsed) == sensor_key();
  }
};
RawProfile open_raw(LibRaw &decoder, const fs::path &path) {
  const int code=decoder.open_file(path.c_str());
  if(code!=LIBRAW_SUCCESS)throw Failure(std::string("LibRaw: ")+libraw_strerror(code));
  hdrer_recover_dng_exposure(decoder,path.c_str());
  RawProfile p;
  p.read(decoder);
  return p;
}
// Fast corruption check for the immutable, app-owned project copies.
std::string raw_checksum(const fs::path &path) {
  Map m(path);
  require(m.length <= 256u * 1024u * 1024u);
  return std::to_string(
      crc32(0, m.ptr<uint8_t>(), static_cast<uInt>(m.length)));
}
void verify_raw_checksum(const fs::path &root, size_t index) {
  std::ifstream crc(root / ("raw-crc-" + std::to_string(index)));
  std::string line;
  if (!std::getline(crc, line) || line != raw_checksum(input(root, index)))
    throw Failure("RAW original checksum mismatch: frame " + std::to_string(index + 1));
}
void raw_info(const fs::path &root, size_t index, hdrer_photo_info &info,
              bool creating) {
  if (!creating) verify_raw_checksum(root, index);
  LibRaw decoder;
  auto profile = open_raw(decoder, input(root, index));
  if (creating)
    save(root / ("raw-crc-" + std::to_string(index)),
         raw_checksum(input(root, index)));
  auto &d = decoder.imgdata;
  auto &s = d.sizes;
  info.width = s.flip & 4 ? s.height : s.width;
  info.height = s.flip & 4 ? s.width : s.height;
  info.orientation = 1;
  info.seconds = d.other.shutter;
  info.iso = d.other.iso_speed;
  info.f_number = d.other.aperture;
  std::snprintf(info.make, sizeof(info.make), "%s", d.idata.make);
  std::snprintf(info.model, sizeof(info.model), "%s", d.idata.model);
  info.present = HDRER_EXIF_SHUTTER | HDRER_EXIF_APERTURE | HDRER_EXIF_ISO |
                 HDRER_EXIF_MAKE | HDRER_EXIF_MODEL;
  if (d.other.focal_len > 0) {
    info.focal_mm = d.other.focal_len;
    info.present |= HDRER_EXIF_FOCAL;
  }
  // Source metadata queries must never rewrite the stored profile or checksums.
  if (!creating) return;
  auto path = root / "raw-profile.txt";
  if (index == 0) {
    save(path, profile.key());
    save(root / "raw-wb.txt", profile.white_balance());
    save(root / "raw-sensor-profile.v2", profile.sensor_key());
    save(root / "raw-camera-color.txt", profile.camera_color);
    fs::remove(root / "raw-sensor-profile.v1");
  } else {
    std::ifstream in(path);
    std::string line;
    if (!std::getline(in, line) || line != profile.key())
      throw Failure("RAW sensor, compression or color profile differs from frame 1");
    const auto sensor_path = fs::exists(root / "raw-sensor-profile.v2")
        ? root / "raw-sensor-profile.v2" : root / "raw-sensor-profile.v1";
    std::ifstream sensor_in(sensor_path);
    if (!std::getline(sensor_in, line) || !profile.matches_sensor_key(line))
      throw Failure("RAW black/white calibration differs from frame 1");
    std::ifstream color_in(root / "raw-camera-color.txt");
    if (!std::getline(color_in, line) || line != profile.camera_color)
      throw Failure("RAW camera color differs from frame 1");
  }
}
// Keep camera channels in 16 bits until after demosaicing. Every frame
// uses the same project-level white balance and linear output space.
void develop_raw_impl(const fs::path &root, size_t index, float seconds,
                 cv::Mat &linear, cv::Mat &valid, cv::Mat &proxy) {
  LibRaw decoder;
  auto profile = open_raw(decoder, input(root, index));
  std::ifstream in(root / "raw-profile.txt");
  std::string line;
  require(std::getline(in, line) && line == profile.key());
  const auto sensor_path = fs::exists(root / "raw-sensor-profile.v2")
      ? root / "raw-sensor-profile.v2" : root / "raw-sensor-profile.v1";
  std::ifstream sensor_in(sensor_path);
  if (sensor_in) {
    std::string stored_sensor;
    require(std::getline(sensor_in, stored_sensor) &&
            profile.matches_sensor_key(stored_sensor));
  }
  auto &d = decoder.imgdata;
  // project.txt stores ISO-normalized exposure (shutter * ISO/100). Verify
  // it matches this file's own metadata instead of assuming ISO 100.
  const double iso = d.other.iso_speed;
  require(std::isfinite(iso) && iso > 0);
  const double expected = double(d.other.shutter) * iso / 100.0;
  require(std::isfinite(expected) && expected > 0);
  require(std::abs(double(seconds) - expected) <=
          std::max(1e-6, 1e-4 * std::max(double(seconds), expected)));
  auto s = d.sizes;
  require(linear.cols == (s.flip & 4 ? s.height : s.width) &&
          linear.rows == (s.flip & 4 ? s.width : s.height));
  auto &p = d.params;
  p.output_bps = 16;
  p.output_color = 1;
  p.no_auto_bright = 1;
  p.adjust_maximum_thr = 0;
  p.use_auto_wb = p.use_camera_wb = 0;
  p.highlight = 1;
  p.user_qual = 3;
  p.gamm[0] = p.gamm[1] = 1;
  p.user_flip = 0;
  std::ifstream wb(root/"raw-wb.txt");
  for(int k=0;k<4;++k){float x=0;require(bool(wb>>x)&&std::isfinite(x)&&x>0);p.user_mul[k]=x;}
  note("RAW: unpacking sensor mosaic");
  const int unpack_status=decoder.unpack();
  if(unpack_status!=LIBRAW_SUCCESS)throw Failure(std::string("LibRaw unpack: ")+libraw_strerror(unpack_status));
  const auto &storage=d.rawdata.sizes;
  if(!d.rawdata.raw_image||storage.raw_pitch<2u*storage.raw_width)throw Failure("Unsupported RAW sample storage: expected integer CFA mosaic");
  if(storage.raw_pitch%2 || s.width+s.left_margin>storage.raw_width ||
      s.height+s.top_margin>storage.raw_height)
    throw Failure("RAW mosaic bounds invalid after unpack");
  note("RAW: building sensor clipping mask");
  cv::Mat clean(s.height, s.width, CV_8U);
  for (int y = 0; y < s.height; y++) {
    auto row = d.rawdata.raw_image +
               size_t(y + s.top_margin) * (storage.raw_pitch / 2) +
               s.left_margin;
    auto mask = clean.ptr<uint8_t>(y);
    for (int x = 0; x < s.width; x++) {
      unsigned channel = profile.xtrans ? 0u :
          unsigned(std::max(0, std::min(3, decoder.COLOR(y, x))));
      const float white_level = profile.xtrans
          ? float(profile.limit) : profile.sensor.white_level[channel];
      mask[x] = float(row[x]) < white_level ? 255 : 0;
    }
  }
  // LibRaw's dcraw_process() applies recorded black-level corrections
  // during development. Use the channel-specific white point for the RAW
  // clipping mask; do not subtract black a second time here.
  // Quality 3 selects AHD on Bayer and three passes on X-Trans.
  // Expand clipped sites over a larger neighborhood for the 6x6 CFA.
  int footprint = profile.xtrans ? 17 : 9;
  cv::erode(clean, clean, cv::Mat::ones(footprint, footprint, CV_8U));
  note("RAW: full-resolution LibRaw demosaic");
  require(decoder.dcraw_process() == LIBRAW_SUCCESS && d.image &&
          d.sizes.iwidth == s.width && d.sizes.iheight == s.height);
  note("RAW: converting demosaiced pixels to linear radiance");
  for (int y = 0; y < s.height; y++)
    for (int x = 0; x < s.width; x++) {
      int u = x, v = y;
      if (s.flip == 3) {
        u = s.width - 1 - x;
        v = s.height - 1 - y;
      }
      if (s.flip == 5) {
        u = y;
        v = s.width - 1 - x;
      }
      if (s.flip == 6) {
        u = s.height - 1 - y;
        v = x;
      }
      if(u<0||v<0||u>=linear.cols||v>=linear.rows)throw Failure("RAW orientation mapping outside output");
      const auto px = d.image[size_t(y) * s.width + x];
      auto &ok = valid.at<uint8_t>(v, u);
      ok = clean.at<uint8_t>(y, x);
      for (int j = 0; j < 3; j++)
        if (px[j] == 65535)
          ok = 0;
      for (int k = 0; k < 3; k++) {
        // LibRaw already converted camera RGB to linear sRGB primaries.
        const float value = px[2-k] / 65535.f;
        linear.ptr<float>(v)[3 * u + k] = value;
        proxy.ptr<uint8_t>(v)[3 * u + k] =
            cv::saturate_cast<uint8_t>(255 * std::sqrt(std::max(0.f, value)));
      }
    }
}
// LibRaw full-resolution demosaicing must not depend on the Dart FFI
// caller's native stack size. Keep processing sequential and preserve AHD.
void develop_raw(const fs::path &root, size_t index, float seconds,
                 cv::Mat &linear, cv::Mat &valid, cv::Mat &proxy) {
#if defined(__ANDROID__)
  struct Work {
    const fs::path &root;
    size_t index;
    float seconds;
    cv::Mat &linear, &valid, &proxy;
    StatusReporter *reporter;
    std::exception_ptr error;
  } work{root,index,seconds,linear,valid,proxy,current_status,{}};
  pthread_attr_t attr;
  if(pthread_attr_init(&attr)!=0)throw Failure("Cannot initialize RAW worker");
  const int stack_status=pthread_attr_setstacksize(&attr,16u*1024u*1024u);
  if(stack_status!=0){pthread_attr_destroy(&attr);throw Failure("Cannot allocate RAW worker stack");}
  pthread_t worker;
  const int start=pthread_create(&worker,&attr,[](void *arg)->void*{
    auto &w=*static_cast<Work*>(arg);
    current_status=w.reporter;
    try{develop_raw_impl(w.root,w.index,w.seconds,w.linear,w.valid,w.proxy);}
    catch(...){w.error=std::current_exception();}
    current_status=nullptr;
    return nullptr;
  },&work);
  pthread_attr_destroy(&attr);
  if(start!=0)throw Failure("Cannot start RAW worker");
  pthread_join(worker,nullptr);
  if(work.error)std::rethrow_exception(work.error);
#else
  develop_raw_impl(root,index,seconds,linear,valid,proxy);
#endif
}
#endif
void project_info(const fs::path &root, size_t i, int method,
                  hdrer_photo_info &info, bool creating = true) {
  if (method == 2) {
#ifdef HDRER_WITH_LIBRAW
    raw_info(root, i, info, creating);
    return;
#else
    throw Failure("RAW unavailable");
#endif
  }
  Map data(input(root, i));
  check(hdrer_photo_metadata(data.ptr<uint8_t>(), data.length, &info));
}
#ifdef HDRER_WITH_LIBRAW
void register_raw(const fs::path &root, const fs::path &out, const Config &c,
                  hdrer_project_progress cb, void *ctx) {
  // Pass 1: develop every frame once, record a linear scene sharpness score
  // and keep the bounded source/mask/proxy files for registration.
  std::vector<double> scores(c.count, 0.0);
  std::vector<double> isos(c.count, 0.0);
  std::vector<FrameGyro> gyros(c.count);
  for (size_t i = 0; i < c.count; ++i)
    gyros[i] = load_frame_gyro(input(root, c.offset + i).concat(".json").string());
  int w = 0, h = 0;
  size_t area = 0;
  for (size_t i = 0; i < c.count; ++i) {
    note(counter("Developing RAW frame", i + 1, c.count));
    auto dir = out / std::to_string(i);
    fs::create_directory(dir);
    LibRaw header;
    open_raw(header, input(root, c.offset + i));
    isos[i] = header.imgdata.other.iso_speed;
    auto s = header.imgdata.sizes;
    const int fw = s.flip & 4 ? s.height : s.width;
    const int fh = s.flip & 4 ? s.width : s.height;
    if (!w) { w = fw; h = fh; area = size_t(w) * h; }
    require(fw == w && fh == h);
    Map source(dir / "source", area * 12), flags(dir / "valid", area);
    Map proxy(dir / "bgr.u8", area * 3);
    cv::Mat linear(h, w, CV_32FC3, source.data), ok(h, w, CV_8U, flags.data);
    cv::Mat a(h, w, CV_8UC3, proxy.data);
    develop_raw(root, c.offset + i, c.times[i], linear, ok, a);
    source.sync();
    flags.sync();
    proxy.sync();
    float sharpness = 0.f;
    check(hdrer_sharpness_score_v1(
        linear.ptr<float>(), uint32_t(w), uint32_t(h), size_t(w) * 3,
        ok.data, size_t(w), 0, 0, uint32_t(w), uint32_t(h), &sharpness));
    scores[i] = double(sharpness);
    save(dir / "sharpness.txt", std::to_string(sharpness));
    tick(cb, ctx, i + 1, c.count * 3);
  }
  // Reference selection is purely scene-linear sharpness; never a median
  // exposure heuristic. Ties prefer the earlier bracketing frame.
  size_t ref = 0;
  for (size_t i = 1; i < c.count; ++i)
    if (scores[i] > scores[ref]) ref = i;
  note("RAW sharpness reference frame " + std::to_string(ref + 1) + "/" +
       std::to_string(c.count));
  save(out / "sharpness.txt", std::to_string(ref));
  const auto available = fs::space(out).available;
  const auto needed = area * (c.count * 17 + 20);
  if (available <= needed) {
    note("Insufficient storage for RAW registration: " +
         std::to_string(needed / 1048576) + " MiB required; " +
         std::to_string(available / 1048576) + " MiB available");
    throw Failure("Insufficient storage for RAW registration");
  }
  // Finalize the reference frame first: move source/valid to the canonical
  // linear.f32/mask.u8 files and mark complete coverage.
  {
    auto dir = out / std::to_string(ref);
    fs::rename(dir / "source", dir / "linear.f32");
    fs::rename(dir / "valid", dir / "mask.u8");
    Map coverage(dir / "coverage.u8", area);
    std::memset(coverage.data, 255, area);
    coverage.sync();
  }
  Map target(out / std::to_string(ref) / "bgr.u8");
  cv::Mat target_mat(h, w, CV_8UC3, target.data);
  for (size_t n = 0; n < c.count; ++n) {
    const size_t i = n;
    if (i == ref) continue;
    note(counter("Matching RAW frame", n + 1, c.count));
    auto dir = out / std::to_string(i);
    {
      Map source(dir / "source"), flags(dir / "valid"), proxy(dir / "bgr.u8");
      Map color(dir / "linear.f32", area * 12), mask(dir / "mask.u8", area),
          coverage(dir / "coverage.u8", area);
      cv::Mat src(h, w, CV_32FC3, source.data), ok(h, w, CV_8U, flags.data);
      cv::Mat a(h, w, CV_8UC3, proxy.data);
      cv::Matx33d H;
      hdrer_registration_info stats{};
      const bool exposure_known = isos[i] > 0 && isos[ref] > 0 &&
          std::isfinite(isos[i]) && std::isfinite(isos[ref]) &&
          c.times[i] > 0 && c.times[ref] > 0;
      const bool use_gyro = gyros[i].usable && gyros[ref].usable;
      hdrer_registration_exposure se{}, te{};
      hdrer_registration_gyro_input sg{}, tg{};
      if (use_gyro) {
        sg.sidecar = &gyros[i].sidecar;
        sg.samples = gyros[i].samples.empty() ? nullptr : gyros[i].samples.data();
        tg.sidecar = &gyros[ref].sidecar;
        tg.samples = gyros[ref].samples.empty() ? nullptr : gyros[ref].samples.data();
      }
      hdrer_registration_gyro_report greport{};
      if (exposure_known) {
        se = {c.times[i], isos[i]};
        te = {c.times[ref], isos[ref]};
        check(hdrer_register_pair_gyro_v1(
            a.data, w, h, a.step, &se, target.ptr<uint8_t>(), w, h,
            target_mat.step, &te, use_gyro ? &sg : nullptr,
            use_gyro ? &tg : nullptr, H.val, &stats, &greport));
      } else {
        check(hdrer_register_pair_gyro_v1(
            a.data, w, h, a.step, nullptr, target.ptr<uint8_t>(), w, h,
            target_mat.step, nullptr, use_gyro ? &sg : nullptr,
            use_gyro ? &tg : nullptr, H.val, &stats, &greport));
      }
      BracketWarp residual;
      if (c.best && !c.direct && (c.stack_mode < 0 || c.stack_tuned) &&
          c.local_strength > 0) {
        Map reference_flags(out / std::to_string(ref) / "mask.u8");
        cv::Mat reference_ok(h, w, CV_8U, reference_flags.data);
        residual = estimate_bracket_warp(a, target_mat, H, ok, reference_ok);
        residual.strength = c.local_strength;
      }
      save(dir / "alignment.txt",
           registration_line(stats) +
               (exposure_known
                    ? "; exposure-normalized"
                    : "; status UNVERIFIABLE: missing exposure/ISO metadata (un-normalized fallback)") +
               "\nlocal: " + residual.status_line() + "\n" +
               gyro_line(greport) + "\n");
      save(dir / "bracket-local.txt", residual.status_line());
      size_t covered = 0;
      for (int y = 0; y < h; y += 32) {
        note(counter("Warping RAW frame", n + 1, c.count) + " · " +
             counter("row", y + 1, h), true);
        int rows = std::min(32, h - y);
        size_t off = size_t(y) * w;
        cv::Mat dst(rows, w, CV_32FC3, color.ptr<float>() + off * 3),
            valid(rows, w, CV_8U, mask.ptr<uint8_t>() + off);
        cv::Mat cov(rows, w, CV_8U, coverage.ptr<uint8_t>() + off);
        auto T = cv::Matx33d(1, 0, 0, 0, 1, -y, 0, 0, 1) * H;
        if (residual.active()) {
          cv::Mat mx, my;
          bracket_coordinates(residual, H.inv(), w, y, rows, mx, my);
          cv::remap(src, dst, mx, my, cv::INTER_LINEAR, cv::BORDER_CONSTANT);
          cv::remap(ok, valid, mx, my, cv::INTER_LINEAR, cv::BORDER_CONSTANT);
          cv::compare(valid, 255, valid, cv::CMP_EQ);
          bracket_geometry(mx, my, src.size(), cov);
          cv::bitwise_and(valid, cov, valid);
          covered += cv::countNonZero(cov);
          tick(cb, ctx, n, c.count);
          continue;
        }
        cv::warpPerspective(src, dst, T, dst.size(), cv::INTER_LINEAR);
        cv::warpPerspective(ok, valid, T, dst.size(), cv::INTER_LINEAR,
                            cv::BORDER_CONSTANT, cv::Scalar(0));
        cv::compare(valid, 255, valid, cv::CMP_EQ);
        cv::Matx33d inv = T.inv();
        for (int r = 0; r < rows; r++)
          for (int x = 0; x < w; x++) {
            auto p = inv * cv::Vec3d(x, r, 1);
            double u = p[0] / p[2], v = p[1] / p[2];
            bool inside = u >= 0 && u <= w - 1 && v >= 0 && v <= h - 1;
            cov.at<uint8_t>(r, x) = inside ? 255 : 0;
            if (!inside) valid.at<uint8_t>(r, x) = 0;
            covered += inside;
          }
        tick(cb, ctx, n, c.count);
      }
      require(covered >= area * .65);
      color.sync();
      mask.sync();
      coverage.sync();
    }
    fs::remove(dir / "source");
    fs::remove(dir / "valid");
    fs::remove(dir / "bgr.u8");
    tick(cb, ctx, c.count * 2 + n + 1, c.count * 3);
  }
  save(out / "size.txt",
       std::to_string(w) + " " + std::to_string(h) + " " + std::to_string(ref));
}
#endif
void merge_raw(const fs::path &dir, const fs::path &out, const Config &c,
               Size s, hdrer_project_progress cb, void *ctx) {
  note("Allocating RAW radiance and coverage buffers");
  size_t area = size_t(s.w) * s.h;
  std::vector<std::unique_ptr<Map>> colors, masks, coverage;
  for (size_t i = 0; i < c.count; i++) {
    auto base = dir / std::to_string(i);
    colors.emplace_back(new Map(base / "linear.f32"));
    masks.emplace_back(new Map(base / "mask.u8"));
    coverage.emplace_back(new Map(base / "coverage.u8"));
    require(colors.back()->length == area * 12 &&
            masks.back()->length == area && coverage.back()->length == area);
  }
  Map hdr(out / "hdr.f32", area * 12), valid(out / "mask.u8", area),
      clipped(out / "clipped.u8", area);
  size_t missing = 0, negative = 0, rejected = 0, protected_pixels=0;
  std::unique_ptr<Map> motion,expanded;
  if(c.best&&!c.direct&&c.algorithm!=2){
    motion=std::make_unique<Map>(out/"motion.u8",area);
    expanded=std::make_unique<Map>(out/"motion-halo.u8",area);
    note("Estimating RAW motion and deghosting mask");
    for(size_t j=0;j<area;++j){
      if(j%(32*s.w)==0){note(counter("RAW motion mask row",j/s.w+1,s.h),true);tick(cb,ctx,j/s.w,2*s.h);}
      size_t best=c.count;
      for(size_t i=0;i<c.count;++i)if(masks[i]->ptr<uint8_t>()[j]&&
          (best==c.count||c.times[i]>c.times[best]))best=i;
      if(best==c.count)continue;
      if(masks[s.ref]->ptr<uint8_t>()[j])best=s.ref;
      auto sample=[&](size_t i){auto p=colors[i]->ptr<float>()+3*j;return cv::Vec3d(p[0],p[1],p[2])/double(c.times[i]);};
      auto anchor=sample(best);
      for(size_t i=0;i<c.count;++i)if(i!=best&&masks[i]->ptr<uint8_t>()[j]){
        const double floor=.002/std::min(c.times[i],c.times[best]);
        if(cv::norm(sample(i)-anchor)>.30*c.motion_tolerance*cv::norm(anchor)+floor){motion->ptr<uint8_t>()[j]=255;break;}
      }
    }
    cv::Mat source(s.h,s.w,CV_8U,motion->data),dest(s.h,s.w,CV_8U,expanded->data);
    cv::dilate(source,dest,cv::Mat::ones(21,21,CV_8U));
  }
  note("Merging RAW radiance rows");
  for (size_t j = 0; j < area; j++) {
    if (j % (32 * s.w) == 0){
      note(counter("Merging RAW row",j/s.w+1,s.h),true);
      tick(cb, ctx, (expanded?s.h:0)+j / s.w, (expanded?2:1)*s.h);
    }
    if (c.direct) {
      bool saturated = coverage.front()->ptr<uint8_t>()[j] && !masks[0]->ptr<uint8_t>()[j];
      missing += saturated;
      clipped.ptr<uint8_t>()[j] = saturated ? 255 : 0;
      auto dst = hdr.ptr<float>() + 3*j;
      std::copy_n(colors[0]->ptr<float>() + 3*j, 3, dst);
      if (!c.edits.empty()) c.edits.front().develop(dst,1.,j%s.w,j/s.w,s.w,s.h,
          [&](int x,int y,std::array<double,3>& p){
              const auto n=size_t(y)*s.w+x;
              if(!coverage.front()->ptr<uint8_t>()[n])return false;
              for(int k=0;k<3;++k)p[k]=colors[0]->ptr<float>()[3*n+k];
              return true;
          });
      for(int k=0;k<3;++k) {
        require(std::isfinite(dst[k]));
        if(dst[k]<0){++negative;dst[k]=0;}
      }
      valid.ptr<uint8_t>()[j] = coverage.front()->ptr<uint8_t>()[j];
      continue;
    }
    size_t best = c.count;
    bool seen = false;
    for (size_t i = 0; i < c.count; i++) {
      seen |= coverage[i]->ptr<uint8_t>()[j] != 0;
      if (!masks[i]->ptr<uint8_t>()[j])
        continue;
      if (best == c.count || c.times[i] > c.times[best])
        best = i;
    }
    if (best == c.count) {
      clipped.ptr<uint8_t>()[j] = seen ? 255 : 0;
      missing += seen;
      // Preserve a measured lower bound rather than render clipped highlights black.
      if(seen){
        size_t shortest=c.count;
        for(size_t i=0;i<c.count;++i)if(coverage[i]->ptr<uint8_t>()[j]&&(shortest==c.count||c.times[i]<c.times[shortest]))shortest=i;
        if(shortest!=c.count){
          auto src=colors[shortest]->ptr<float>()+3*j;
          cv::Vec3d lower(src[0]/double(c.times[shortest]),src[1]/double(c.times[shortest]),src[2]/double(c.times[shortest]));
          if(!c.edits.empty())c.edits[shortest].develop(lower.val,c.times[shortest],j%s.w,j/s.w,s.w,s.h,
            [&](int x,int y,std::array<double,3>& p){const auto n=size_t(y)*s.w+x;if(!coverage[shortest]->ptr<uint8_t>()[n])return false;for(int k=0;k<3;++k)p[k]=colors[shortest]->ptr<float>()[3*n+k]/double(c.times[shortest]);return true;});
          for(int k=0;k<3;++k){require(std::isfinite(lower[k])&&lower[k]<=std::numeric_limits<float>::max());hdr.ptr<float>()[3*j+k]=float(std::max(0.,lower[k]));}
          valid.ptr<uint8_t>()[j]=255;
        }
      }
      continue;
    }
    if (masks[s.ref]->ptr<uint8_t>()[j])
      best = s.ref;
    auto sample = [&](size_t i) {
      auto p = colors[i]->ptr<float>() + 3 * j;
      return cv::Vec3d(p[0], p[1], p[2]) / double(c.times[i]);
    };
    if(c.algorithm==1&&(!expanded||expanded->ptr<uint8_t>()[j])&&!masks[s.ref]->ptr<uint8_t>()[j]){
      auto usable=[&](size_t i){return masks[i]->ptr<uint8_t>()[j]!=0;};
      auto agree=[&](size_t i,size_t k){
        auto a=sample(i),b=sample(k);
        return cv::norm(a-b)<=.30*c.motion_tolerance*std::min(cv::norm(a),cv::norm(b))+.002/std::min(c.times[i],c.times[k]);
      };
      best=hdrer::majority_anchor(c.count,best,usable,agree,[&](size_t i){return c.times[i];});
    }
    auto anchor = sample(best);
    auto develop=[&](size_t i,cv::Vec3d& v){
        if(c.edits.empty())return;
        c.edits[i].develop(v.val,c.times[i],j%s.w,j/s.w,s.w,s.h,
            [&](int x,int y,std::array<double,3>& p){
                const auto n=size_t(y)*s.w+x;
                if(!masks[i]->ptr<uint8_t>()[n])return false;
                for(int k=0;k<3;++k)p[k]=colors[i]->ptr<float>()[3*n+k]/double(c.times[i]);
                return true;
            });
    };
    // Keep the motion core sharp. Feather the two outer rings only among
    // radiometrically consistent observations; incompatible frames cannot
    // contribute to the transition.
    float alpha=0;
    if(expanded&&expanded->ptr<uint8_t>()[j]){
      // Prefer temporal consistency across the entire motion halo.
      if(masks[s.ref]->ptr<uint8_t>()[j])alpha=1.f;
      else {
      int x=int(j%s.w),y=int(j/s.w),distance=3;
      for(int yy=std::max(0,y-2);yy<=std::min(int(s.h)-1,y+2);++yy)
        for(int xx=std::max(0,x-2);xx<=std::min(int(s.w)-1,x+2);++xx)
          if(motion->ptr<uint8_t>()[size_t(yy)*s.w+xx])
            distance=std::min(distance,std::max(std::abs(xx-x),std::abs(yy-y)));
      alpha=distance<=1||!c.feather?1.f:float(4-distance)/3.f;
      }
    }
    cv::Vec3d sum(0, 0, 0);
    double weight = 0;
    for (size_t i = 0; i < c.count; i++) {
      if (!masks[i]->ptr<uint8_t>()[j])
        continue;
      auto v = sample(i);
      if(alpha>=1&&i!=best){++rejected;continue;}
      double floor = .002 / std::min(c.times[i], c.times[best]);
      const double tolerance=(alpha>0?.12:.4)*c.motion_tolerance;
      if (c.algorithm!=2 && cv::norm(v - anchor) > tolerance * cv::norm(anchor) + floor) {
        ++rejected;
        continue;
      }
      develop(i,v);
      sum += v * c.times[i];
      weight += c.times[i];
    }
    require(weight > 0);
    if(alpha>0)++protected_pixels;
    auto edited_anchor=anchor;
    develop(best,edited_anchor);
    for (int k = 0; k < 3; k++) {
      double x = (1-alpha)*sum[k] / weight + alpha*edited_anchor[k];
      negative += x < 0;
      require(std::isfinite(x) && x <= std::numeric_limits<float>::max());
      hdr.ptr<float>()[3 * j + k] = float(std::max(0., x));
    }
    valid.ptr<uint8_t>()[j] = 255;
  }
  require(cv::countNonZero(cv::Mat(s.h, s.w, CV_8U, valid.data)) > 0);
  note("Flushing RAW radiance, coverage and clipping buffers");
  hdr.sync();
  valid.sync();
  clipped.sync();
  save(out / "raw-stats.txt", (c.direct ? "saturated_pixels " : "no_usable_exposure ") + std::to_string(missing) +
                                  "\nmotion_samples_rejected " + std::to_string(rejected) +
                                  "\nnegative_channels_clamped " +
                                  std::to_string(negative) + "\n");
  if(expanded){
    save(out/"motion.txt",std::to_string(protected_pixels)+" spatially protected RAW pixels");
    expanded.reset();motion.reset();
    fs::remove(out/"motion.u8");fs::remove(out/"motion-halo.u8");
  }
  tick(cb, ctx, s.h, s.h);
}

void verify_raw_inputs(const fs::path &root, const Config &c) {
  if (c.method != 2)
    return;
#ifdef HDRER_WITH_LIBRAW
  // Verify immutable originals before touching any saved metadata.
  for (size_t i = 0; i < c.count; ++i)
    verify_raw_checksum(root, i);
  auto decoder = std::make_unique<LibRaw>();
  const auto profile = open_raw(*decoder, input(root, 0));
  decoder.reset();
  const auto path = root / "raw-profile.txt";
  std::string stored;
  {
    std::ifstream settings(path);
    require(bool(std::getline(settings, stored)));
  }
  const bool legacy = profile.matches_legacy(stored);
  require(legacy || stored == profile.key());
  if (legacy) {
    // The v1 key included per-frame WB. Only drop those four coefficients;
    // all sensor, decoder, white-level, and matrix fields must still match.
    for (size_t i = 1; i < c.count; ++i) {
      auto frame = std::make_unique<LibRaw>();
      require(open_raw(*frame, input(root, i)).key() == profile.key());
    }
    // Write the WB first and commit the profile last. A failed/interrupted
    // migration leaves the v1 profile intact and can be retried. Existing
    // stage checkpoints and project/user settings are deliberately preserved.
    const auto wb_temp = root / "raw-wb.txt.migration";
    const auto key_temp = root / "raw-profile.txt.migration";
    save(wb_temp, profile.white_balance());
    fs::rename(wb_temp, root / "raw-wb.txt");
    save(key_temp, profile.key());
    fs::rename(key_temp, path);
  }
  std::ifstream wb(root / "raw-wb.txt");
  for (int i = 0; i < 4; ++i) {
    float x = 0;
    require(bool(wb >> x) && std::isfinite(x) && x > 0);
  }
  wb >> std::ws;
  require(wb.eof());
#else
  (void)root;
  throw Failure("RAW unavailable");
#endif
}
