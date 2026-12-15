#import "Bridge.h"
#include "hdrer/project.h"
#include "hdrer/analyze.h"
#include <string>
#include <vector>
static int callback(void* context,uint32_t done,uint32_t total){
    HDRerProgress block=(__bridge HDRerProgress)context;
    return block(done,total)?1:0;
}
@implementation HDRerBridge
+ (NSInteger)createProject:(NSString *)root paths:(NSArray<NSString *> *)paths responseMethod:(NSInteger)method {
    try {
        std::vector<std::string> strings;
        std::vector<const char*> pointers;
        for(NSString* path in paths)strings.emplace_back(path.fileSystemRepresentation);
        for(auto& path:strings)pointers.push_back(path.c_str());
        return hdrer_project_create(root.fileSystemRepresentation,pointers.data(),pointers.size(),int(method));
    } catch (...) { return HDRER_NUMERIC_ERROR; }
}
+ (NSInteger)createRotational:(NSString *)root paths:(NSArray<NSString *> *)paths groupSizes:(NSArray<NSNumber *> *)sizes responseMethod:(NSInteger)method projection:(NSInteger)projection focalRatio:(double)focalRatio {
    try {
        if(paths.count<4||paths.count>64||sizes.count<2||sizes.count>16)return HDRER_INVALID_ARGUMENT;
        std::vector<uint32_t> groups;
        for(NSNumber* number in sizes){NSInteger n=number.integerValue;if(n<2||n>16)return HDRER_INVALID_ARGUMENT;groups.push_back(uint32_t(n));}
        std::vector<std::string> strings;std::vector<const char*> pointers;
        for(NSString* path:paths)strings.emplace_back(path.fileSystemRepresentation);
        for(auto& path:strings)pointers.push_back(path.c_str());
        return hdrer_project_create_rotational(root.fileSystemRepresentation,pointers.data(),pointers.size(),groups.data(),groups.size(),int(method),int(projection),focalRatio);
    }catch(...){return HDRER_NUMERIC_ERROR;}
}
+ (NSInteger)createGrouped:(NSString *)root paths:(NSArray<NSString *> *)paths groupSizes:(NSArray<NSNumber *> *)sizes responseMethod:(NSInteger)method {
    try {
        if(paths.count<2||paths.count>64||sizes.count<1||sizes.count>16)return HDRER_INVALID_ARGUMENT;
        std::vector<uint32_t> groups;
        for(NSNumber* number in sizes){
            NSInteger n=number.integerValue;
            if(n<2||n>16)return HDRER_INVALID_ARGUMENT;
            groups.push_back(uint32_t(n));
        }
        std::vector<std::string> strings;
        std::vector<const char*> pointers;
        for(NSString* path in paths)strings.emplace_back(path.fileSystemRepresentation);
        for(auto& path:strings)pointers.push_back(path.c_str());
        return hdrer_project_create_grouped(root.fileSystemRepresentation,pointers.data(),pointers.size(),groups.data(),groups.size(),int(method));
    } catch (...) { return HDRER_NUMERIC_ERROR; }
}
+ (NSInteger)createStack:(NSString *)root paths:(NSArray<NSString *> *)paths mode:(NSInteger)mode {
    try {
        if(paths.count<2||paths.count>16||mode<0||mode>2)return HDRER_INVALID_ARGUMENT;
        std::vector<std::string> strings;
        std::vector<const char*> pointers;
        for(NSString* path in paths)strings.emplace_back(path.fileSystemRepresentation);
        for(auto& path:strings)pointers.push_back(path.c_str());
        return hdrer_project_create_stack(root.fileSystemRepresentation,pointers.data(),pointers.size(),int(mode));
    } catch (...) { return HDRER_NUMERIC_ERROR; }
}
+ (NSArray<NSNumber *> *)analyzePaths:(NSArray<NSString *> *)paths progress:(HDRerProgress)progress {
    try {
        if(paths.count<2||paths.count>24)return nil;
        std::vector<std::string> strings;std::vector<const char*> pointers;
        for(NSString* path:paths)strings.emplace_back(path.fileSystemRepresentation);
        for(auto& path:strings)pointers.push_back(path.c_str());
        std::vector<uint32_t> ids(paths.count),dups(paths.count);hdrer_analysis report{};
        if(hdrer_analyze_paths(pointers.data(),pointers.size(),ids.data(),dups.data(),&report,callback,(__bridge void*)progress)!=HDRER_OK)return nil;
        NSMutableArray<NSNumber*>* result=[NSMutableArray arrayWithObjects:@(int(report.suggestion)),@(report.duplicate_count),nil];
        for(auto id:ids)[result addObject:@(id)];
        for(auto d:dups)[result addObject:@(d==UINT32_MAX?-1:int(d))];
        return result;
    }catch(...){return nil;}
}
+ (NSInteger)completed:(NSString *)root {
    uint32_t n=0;
    return hdrer_project_completed(root.fileSystemRepresentation,&n)==HDRER_OK?NSInteger(n):-1;
}
+ (NSInteger)run:(NSString *)root stage:(NSInteger)stage progress:(HDRerProgress)progress {
    return hdrer_project_run(root.fileSystemRepresentation,uint32_t(stage),callback,(__bridge void*)progress);
}
+ (NSInteger)reset:(NSString *)root stage:(NSInteger)stage {
    return hdrer_project_reset(root.fileSystemRepresentation,uint32_t(stage));
}
@end
