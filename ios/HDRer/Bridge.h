#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
typedef BOOL (^HDRerProgress)(uint32_t done,uint32_t total);
@interface HDRerBridge : NSObject
+ (NSInteger)createProject:(NSString *)root paths:(NSArray<NSString *> *)paths responseMethod:(NSInteger)method NS_SWIFT_NAME(create(root:paths:method:));
+ (NSInteger)createRotational:(NSString *)root paths:(NSArray<NSString *> *)paths groupSizes:(NSArray<NSNumber *> *)sizes responseMethod:(NSInteger)method projection:(NSInteger)projection focalRatio:(double)focalRatio NS_SWIFT_NAME(createRotational(root:paths:groupSizes:method:projection:focalRatio:));
+ (NSInteger)createGrouped:(NSString *)root paths:(NSArray<NSString *> *)paths groupSizes:(NSArray<NSNumber *> *)sizes responseMethod:(NSInteger)method NS_SWIFT_NAME(createGrouped(root:paths:groupSizes:method:));
+ (NSInteger)createStack:(NSString *)root paths:(NSArray<NSString *> *)paths mode:(NSInteger)mode NS_SWIFT_NAME(createStack(root:paths:mode:));
+ (nullable NSArray<NSNumber *> *)analyzePaths:(NSArray<NSString *> *)paths progress:(HDRerProgress)progress NS_SWIFT_NAME(analyze(paths:progress:));
+ (NSInteger)completed:(NSString *)root NS_SWIFT_NAME(completed(root:));
+ (NSInteger)run:(NSString *)root stage:(NSInteger)stage progress:(HDRerProgress)progress NS_SWIFT_NAME(run(root:stage:progress:));
+ (NSInteger)reset:(NSString *)root stage:(NSInteger)stage NS_SWIFT_NAME(reset(root:stage:));
@end
NS_ASSUME_NONNULL_END
