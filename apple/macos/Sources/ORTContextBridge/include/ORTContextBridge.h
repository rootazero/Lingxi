#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, LXContextORTElementType) {
    LXContextORTElementTypeFloat = 1,
    LXContextORTElementTypeInt64 = 7,
    LXContextORTElementTypeBool = 9,
};

FOUNDATION_EXPORT NSErrorDomain const LXContextORTErrorDomain;
typedef NS_ERROR_ENUM(LXContextORTErrorDomain, LXContextORTError) {
    LXContextORTErrorUnavailable = 1,
    LXContextORTErrorTensor = 2,
    LXContextORTErrorRun = 3,
    LXContextORTErrorOutput = 4,
};
FOUNDATION_EXPORT NSString *LXContextORTBuildInfo(void);

@interface LXContextORTTensor : NSObject
- (nullable instancetype)initWithData:(NSMutableData *)data
                         elementType:(LXContextORTElementType)elementType
                               shape:(NSArray<NSNumber *> *)shape
                               error:(NSError **)error;
- (nullable NSData *)copyFloatDataWithError:(NSError **)error;
@end

@interface LXContextORTSession : NSObject
- (nullable instancetype)initWithModelData:(NSData *)modelData error:(NSError **)error;
- (nullable instancetype)initWithModelPath:(NSString *)modelPath error:(NSError **)error;
- (nullable NSDictionary<NSString *, LXContextORTTensor *> *)runWithInputs:(NSDictionary<NSString *, LXContextORTTensor *> *)inputs
                                                                  error:(NSError **)error;
/// Explicit output names; models with a different output set (for example the
/// pinyin decoder) must not rely on the fixed context-scoring output list.
- (nullable NSDictionary<NSString *, LXContextORTTensor *> *)runWithInputs:(NSDictionary<NSString *, LXContextORTTensor *> *)inputs
                                                              outputNames:(NSArray<NSString *> *)outputNames
                                                                   error:(NSError **)error;
@end

NS_ASSUME_NONNULL_END
