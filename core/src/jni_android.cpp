#if defined(__ANDROID__)
#include <jni.h>
#include "hdrer/dng.h"
#include <cstdint>
#include <limits>

namespace {

const uint8_t* direct_buffer(JNIEnv* env, jobject buffer, jint length) {
    if (!buffer || length <= 0) return nullptr;
    void* addr = env->GetDirectBufferAddress(buffer);
    const jlong capacity = env->GetDirectBufferCapacity(buffer);
    if (!addr || capacity < 0 || static_cast<jlong>(length) > capacity) return nullptr;
    return static_cast<const uint8_t*>(addr);
}

} // namespace

/* Kotlin:
 *   object NativeDng {
 *       init { System.loadLibrary("hdrer_core") }
 *       @JvmStatic external fun nativeWriteDng(
 *           raw: ByteBuffer, rawLength: Int,
 *           wire: ByteBuffer, wireLength: Int,
 *           path: String): Int
 *   }
 * Both buffers must be direct and remain reachable for the duration of the
 * call. Returns the hdrer_dng_write_wire status code.
 */
extern "C" JNIEXPORT jint JNICALL
Java_com_hdrer_hdrer_1studio_NativeDng_nativeWriteDng(
    JNIEnv* env, jclass, jobject raw, jint raw_length, jobject wire,
    jint wire_length, jstring path) {
    if (!path) return 1;
    const uint8_t* raw_ptr = direct_buffer(env, raw, raw_length);
    const uint8_t* wire_ptr = direct_buffer(env, wire, wire_length);
    if (!raw_ptr || !wire_ptr) return 1;
    const char* utf = env->GetStringUTFChars(path, nullptr);
    if (!utf) return 1;
    const int rc = hdrer_dng_write_wire(raw_ptr, static_cast<size_t>(raw_length),
                                        wire_ptr, static_cast<size_t>(wire_length), utf);
    env->ReleaseStringUTFChars(path, utf);
    return static_cast<jint>(rc);
}

#endif // __ANDROID__
