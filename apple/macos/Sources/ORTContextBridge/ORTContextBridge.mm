#import "ORTContextBridge.h"
#include <onnxruntime/onnxruntime_cxx_api.h>
#include <array>
#include <optional>
#include <string>
#include <vector>

NSErrorDomain const LXContextORTErrorDomain = @"LingxiORTContext";

NSString *LXContextORTBuildInfo(void) {
    return [NSString stringWithUTF8String:Ort::GetApi().GetBuildInfoString()];
}

static void setError(NSError **error, LXContextORTError code) {
    // Native exception messages can contain paths or model inputs; never export them.
    if (error) *error = [NSError errorWithDomain:LXContextORTErrorDomain code:code
        userInfo:@{NSLocalizedDescriptionKey: @"Local context computation unavailable"}];
}

@interface LXContextORTTensor ()
- (instancetype)initWithValue:(Ort::Value)value;
- (Ort::Value &)value;
@end

@implementation LXContextORTTensor {
    std::optional<Ort::Value> _value;
    NSMutableData *_owner;
}

- (nullable instancetype)initWithData:(NSMutableData *)data
                         elementType:(LXContextORTElementType)elementType
                               shape:(NSArray<NSNumber *> *)shape
                               error:(NSError **)error {
    if (!(self = [super init])) return nil;
    if (elementType != LXContextORTElementTypeFloat && elementType != LXContextORTElementTypeInt64 &&
        elementType != LXContextORTElementTypeBool) {
        setError(error, LXContextORTErrorTensor);
        return nil;
    }
    try {
        std::vector<int64_t> dimensions;
        for (NSNumber *dimension in shape) dimensions.push_back(dimension.longLongValue);
        auto memory = Ort::MemoryInfo::CreateCpu(OrtArenaAllocator, OrtMemTypeDefault);
        _value.emplace(Ort::Value::CreateTensor(memory, data.mutableBytes, data.length,
            dimensions.data(), dimensions.size(), static_cast<ONNXTensorElementDataType>(elementType)));
        _owner = data;
        return self;
    } catch (const std::exception &) {
        setError(error, LXContextORTErrorTensor);
        return nil;
    }
}

- (instancetype)initWithValue:(Ort::Value)value {
    if ((self = [super init])) _value.emplace(std::move(value));
    return self;
}

- (Ort::Value &)value { return *_value; }

- (nullable NSData *)copyFloatDataWithError:(NSError **)error {
    try {
        const auto info = _value->GetTensorTypeAndShapeInfo();
        if (info.GetElementType() != ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT) {
            setError(error, LXContextORTErrorOutput);
            return nil;
        }
        return [NSData dataWithBytes:_value->GetTensorData<float>() length:info.GetElementCount() * sizeof(float)];
    } catch (const std::exception &) {
        setError(error, LXContextORTErrorOutput);
        return nil;
    }
}
@end

@implementation LXContextORTSession {
    std::optional<Ort::Env> _env;
    std::optional<Ort::Session> _session;
}

- (nullable instancetype)initWithModelPath:(NSString *)modelPath error:(NSError **)error {
    return [self initWithPath:modelPath data:nil error:error];
}

- (nullable instancetype)initWithModelData:(NSData *)modelData error:(NSError **)error {
    return [self initWithPath:nil data:modelData error:error];
}

- (nullable instancetype)initWithPath:(nullable NSString *)path data:(nullable NSData *)data error:(NSError **)error {
    if (!(self = [super init])) return nil;
    if (NSThread.isMainThread || std::string(OrtGetApiBase()->GetVersionString()) != "1.24.2" ||
        std::string(Ort::GetApi().GetBuildInfoString()).find("3ba85bd") == std::string::npos) {
        setError(error, LXContextORTErrorUnavailable);
        return nil;
    }
    try {
        _env.emplace(ORT_LOGGING_LEVEL_FATAL, "lingxi-local-context",
            [](void *, OrtLoggingLevel, const char *, const char *, const char *, const char *) {}, nullptr);
        Ort::SessionOptions options;
        options.SetIntraOpNumThreads(1);
        options.SetGraphOptimizationLevel(GraphOptimizationLevel::ORT_ENABLE_ALL);
        if (data) {
            _session.emplace(*_env, data.bytes, data.length, options);
        } else {
            _session.emplace(*_env, path.UTF8String, options);
        }
        return self;
    } catch (const std::exception &) {
        setError(error, LXContextORTErrorUnavailable);
        return nil;
    }
}

- (nullable NSDictionary<NSString *, LXContextORTTensor *> *)runWithInputs:(NSDictionary<NSString *, LXContextORTTensor *> *)inputs
                                                                  error:(NSError **)error {
    return [self runWithInputs:inputs
                   outputNames:@[@"scores", @"next_k", @"next_v", @"next_h", @"next_z"]
                        error:error];
}

- (nullable NSDictionary<NSString *, LXContextORTTensor *> *)runWithInputs:(NSDictionary<NSString *, LXContextORTTensor *> *)inputs
                                                              outputNames:(NSArray<NSString *> *)outputNames
                                                                   error:(NSError **)error {
    if (NSThread.isMainThread) {
        setError(error, LXContextORTErrorRun);
        return nil;
    }
    if (outputNames.count == 0) {
        setError(error, LXContextORTErrorRun);
        return nil;
    }
    try {
        NSArray<NSString *> *keys = [[inputs allKeys] sortedArrayUsingSelector:@selector(compare:)];
        std::vector<const char *> names;
        std::vector<const OrtValue *> values;
        for (NSString *key in keys) {
            names.push_back(key.UTF8String);
            values.push_back([inputs[key] value]);
        }
        std::vector<const char *> outputs;
        outputs.reserve(outputNames.count);
        for (NSString *name in outputNames) outputs.push_back(name.UTF8String);
        std::vector<OrtValue *> rawOutputs(outputs.size(), nullptr);
        auto status = Ort::GetApi().Run(*_session, nullptr, names.data(), values.data(), values.size(),
            outputs.data(), outputs.size(), rawOutputs.data());
        std::vector<Ort::Value> results;
        for (auto value : rawOutputs) results.emplace_back(value);
        Ort::ThrowOnError(status); // RAII releases partial outputs on error too.
        NSMutableDictionary *result = [NSMutableDictionary dictionary];
        for (size_t index = 0; index < results.size(); ++index) {
            result[[NSString stringWithUTF8String:outputs[index]]] = [[LXContextORTTensor alloc] initWithValue:std::move(results[index])];
        }
        return result;
    } catch (const std::exception &) {
        setError(error, LXContextORTErrorRun);
        return nil;
    }
}
@end
