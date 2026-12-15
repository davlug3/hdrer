#include <jni.h>
#include <cmath>
#include <string>
#include <vector>
#include "hdrer/project.h"
#include "hdrer/analyze.h"
namespace {
std::string str(JNIEnv* env,jstring s){
    if(!s)return {};
    const char* p=env->GetStringUTFChars(s,nullptr);
    if(!p)return {};
    std::string out(p);env->ReleaseStringUTFChars(s,p);return out;
}
struct Progress{JNIEnv* env;jobject object;jmethodID method;};
int progress(void* p,uint32_t done,uint32_t total){
    auto* a=static_cast<Progress*>(p);
    bool cancelled=a->env->CallBooleanMethod(a->object,a->method,jint(done),jint(total));
    return cancelled||a->env->ExceptionCheck();
}
}
extern "C" JNIEXPORT jint JNICALL Java_com_hdrer_personal_Native_create(JNIEnv* env,jobject,jstring root,jobjectArray files,jint method){
    if(!root||!files)return HDRER_INVALID_ARGUMENT;
    jsize n=env->GetArrayLength(files);if(n<2||n>16)return HDRER_INVALID_ARGUMENT;
    std::vector<std::string> paths;std::vector<const char*> ptrs;
    for(jsize i=0;i<n;++i){
        auto s=static_cast<jstring>(env->GetObjectArrayElement(files,i));
        paths.push_back(str(env,s));env->DeleteLocalRef(s);
    }
    for(auto& s:paths)ptrs.push_back(s.c_str());
    return hdrer_project_create(str(env,root).c_str(),ptrs.data(),ptrs.size(),method);
}
extern "C" JNIEXPORT jint JNICALL Java_com_hdrer_personal_Native_completed(JNIEnv* env,jobject,jstring root){
    uint32_t count=0;
    return hdrer_project_completed(str(env,root).c_str(),&count)==HDRER_OK?jint(count):-1;
}
extern "C" JNIEXPORT jint JNICALL Java_com_hdrer_personal_Native_run(JNIEnv* env,jobject self,jstring root,jint stage){
    auto cls=env->GetObjectClass(self);auto method=env->GetMethodID(cls,"onProgress","(II)Z");
    if(!method)return HDRER_INVALID_ARGUMENT;
    Progress ctx{env,self,method};
    return hdrer_project_run(str(env,root).c_str(),uint32_t(stage),progress,&ctx);
}
extern "C" JNIEXPORT jint JNICALL Java_com_hdrer_personal_Native_reset(JNIEnv* env,jobject,jstring root,jint stage){
    return hdrer_project_reset(str(env,root).c_str(),uint32_t(stage));
}
extern "C" JNIEXPORT jint JNICALL Java_com_hdrer_personal_Native_createGrouped(JNIEnv* env,jobject,jstring root,jobjectArray files,jintArray sizes,jint method){
    if(!root||!files||!sizes)return HDRER_INVALID_ARGUMENT;
    jsize n=env->GetArrayLength(files),g=env->GetArrayLength(sizes);
    if(n<2||n>64||g<1||g>16)return HDRER_INVALID_ARGUMENT;
    try{
        std::vector<jint> raw(g);env->GetIntArrayRegion(sizes,0,g,raw.data());
        if(env->ExceptionCheck())return HDRER_INVALID_ARGUMENT;
        std::vector<uint32_t> groups;
        for(auto k:raw){if(k<2||k>16)return HDRER_INVALID_ARGUMENT;groups.push_back(uint32_t(k));}
        std::vector<std::string> paths;std::vector<const char*> ptrs;
        for(jsize i=0;i<n;++i){
            auto s=static_cast<jstring>(env->GetObjectArrayElement(files,i));
            paths.push_back(str(env,s));env->DeleteLocalRef(s);
            if(env->ExceptionCheck()||paths.back().empty())return HDRER_INVALID_ARGUMENT;
        }
        for(auto& s:paths)ptrs.push_back(s.c_str());
        return hdrer_project_create_grouped(str(env,root).c_str(),ptrs.data(),ptrs.size(),groups.data(),groups.size(),method);
    }catch(...){return HDRER_NUMERIC_ERROR;}
}

extern "C" JNIEXPORT jint JNICALL Java_com_hdrer_personal_Native_createStack(JNIEnv* env,jobject,jstring root,jobjectArray files,jint mode){
    if(!root||!files||mode<0||mode>2)return HDRER_INVALID_ARGUMENT;
    jsize n=env->GetArrayLength(files);if(n<2||n>16)return HDRER_INVALID_ARGUMENT;
    try{
        std::vector<std::string> paths;std::vector<const char*> ptrs;
        for(jsize i=0;i<n;++i){
            auto s=static_cast<jstring>(env->GetObjectArrayElement(files,i));
            paths.push_back(str(env,s));env->DeleteLocalRef(s);
            if(env->ExceptionCheck()||paths.back().empty())return HDRER_INVALID_ARGUMENT;
        }
        for(auto& s:paths)ptrs.push_back(s.c_str());
        return hdrer_project_create_stack(str(env,root).c_str(),ptrs.data(),ptrs.size(),mode);
    }catch(...){return HDRER_NUMERIC_ERROR;}
}

extern "C" JNIEXPORT jintArray JNICALL Java_com_hdrer_personal_Native_analyze(JNIEnv* env,jobject self,jobjectArray files){
    if(!files)return nullptr;
    jsize n=env->GetArrayLength(files);if(n<2||n>24)return nullptr;
    try{
        std::vector<std::string> paths;std::vector<const char*> ptrs;
        for(jsize i=0;i<n;++i){auto s=static_cast<jstring>(env->GetObjectArrayElement(files,i));
            paths.push_back(str(env,s));env->DeleteLocalRef(s);
            if(env->ExceptionCheck()||paths.back().empty())return nullptr;}
        for(auto& s:paths)ptrs.push_back(s.c_str());
        auto cls=env->GetObjectClass(self);auto method=env->GetMethodID(cls,"onProgress","(II)Z");
        if(!method)return nullptr;
        Progress ctx{env,self,method};
        std::vector<uint32_t> ids(n),dups(n);hdrer_analysis report{};
        if(hdrer_analyze_paths(ptrs.data(),ptrs.size(),ids.data(),dups.data(),&report,progress,&ctx)!=HDRER_OK)return nullptr;
        std::vector<jint> result={jint(report.suggestion),jint(report.duplicate_count)};
        for(auto id:ids)result.push_back(jint(id));
        for(auto d:dups)result.push_back(d==UINT32_MAX?-1:jint(d));
        auto out=env->NewIntArray(jsize(result.size()));
        if(out)env->SetIntArrayRegion(out,0,jsize(result.size()),result.data());
        return out;
    }catch(...){return nullptr;}
}

extern "C" JNIEXPORT jint JNICALL Java_com_hdrer_personal_Native_createRotational(JNIEnv* env,jobject,jstring root,jobjectArray files,jintArray sizes,jint method,jint projection,jdouble focalRatio){
    if(!root||!files||!sizes)return HDRER_INVALID_ARGUMENT;
    jsize n=env->GetArrayLength(files),g=env->GetArrayLength(sizes);
    if(n<4||n>64||g<2||g>16)return HDRER_INVALID_ARGUMENT;
    try{
        std::vector<jint> raw(g);env->GetIntArrayRegion(sizes,0,g,raw.data());
        if(env->ExceptionCheck())return HDRER_INVALID_ARGUMENT;
        std::vector<uint32_t> groups;
        for(auto k:raw){if(k<2||k>16)return HDRER_INVALID_ARGUMENT;groups.push_back(uint32_t(k));}
        std::vector<std::string> paths;std::vector<const char*> ptrs;
        for(jsize i=0;i<n;++i){
            auto s=static_cast<jstring>(env->GetObjectArrayElement(files,i));
            paths.push_back(str(env,s));env->DeleteLocalRef(s);
            if(env->ExceptionCheck()||paths.back().empty())return HDRER_INVALID_ARGUMENT;
        }
        for(auto& s:paths)ptrs.push_back(s.c_str());
        return hdrer_project_create_rotational(str(env,root).c_str(),ptrs.data(),ptrs.size(),groups.data(),groups.size(),method,projection,focalRatio);
    }catch(...){return HDRER_NUMERIC_ERROR;}
}

extern "C" JNIEXPORT jint JNICALL Java_com_hdrer_personal_Native_createCalibrated(JNIEnv* env,jobject,jstring root,jobjectArray files,jintArray sizes,jint method,jint projection,jdoubleArray profile){
    if(!root||!files||!sizes||!profile||env->GetArrayLength(profile)!=11)return HDRER_INVALID_ARGUMENT;
    jsize n=env->GetArrayLength(files),g=env->GetArrayLength(sizes);
    if(n<4||n>64||g<2||g>16)return HDRER_INVALID_ARGUMENT;
    try{
        std::vector<jint> raw(g);env->GetIntArrayRegion(sizes,0,g,raw.data());
        if(env->ExceptionCheck())return HDRER_INVALID_ARGUMENT;
        std::vector<uint32_t> groups;
        for(auto k:raw){if(k<2||k>16)return HDRER_INVALID_ARGUMENT;groups.push_back(uint32_t(k));}
        std::vector<std::string> paths;std::vector<const char*> ptrs;
        for(jsize i=0;i<n;++i){
            auto s=static_cast<jstring>(env->GetObjectArrayElement(files,i));
            paths.push_back(str(env,s));env->DeleteLocalRef(s);
            if(env->ExceptionCheck()||paths.back().empty())return HDRER_INVALID_ARGUMENT;
        }
        for(auto& s:paths)ptrs.push_back(s.c_str());
        double v[11];env->GetDoubleArrayRegion(profile,0,11,v);
        if(env->ExceptionCheck()||!std::isfinite(v[0])||!std::isfinite(v[1])||v[0]<1||v[1]<1||v[0]>32766||v[1]>32766||std::floor(v[0])!=v[0]||std::floor(v[1])!=v[1])return HDRER_INVALID_ARGUMENT;
        hdrer_rotation_camera k{uint32_t(v[0]),uint32_t(v[1]),v[2],v[3],v[4],v[5],{}};
        hdrer_lens_distortion d{v[6],v[7],v[8],v[9],v[10]};
        std::vector<hdrer_rotation_camera> ks(g,k);std::vector<hdrer_lens_distortion> ds(g,d);
        return hdrer_project_create_calibrated(str(env,root).c_str(),ptrs.data(),ptrs.size(),groups.data(),groups.size(),method,projection,ks.data(),ds.data());
    }catch(...){return HDRER_NUMERIC_ERROR;}
}
