#include <jni.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

#include "lingxi_track_a.h"

static void fail(JNIEnv *env, const char *operation, uint32_t status) {
    if ((*env)->ExceptionCheck(env)) return;
    char message[96];
    snprintf(message, sizeof(message), "%s (%u)", operation, status);
    jclass type = (*env)->FindClass(env, "dev/lingxi/android/NativeImeException");
    if (type != NULL) (*env)->ThrowNew(env, type, message);
}

static LxBytes bytes(const uint8_t *data, size_t length) {
    return (LxBytes){.ptr = data, .len = (uint32_t)length};
}

static LxBytes borrow_array(JNIEnv *env, jbyteArray input, jbyte **borrowed) {
    if (input == NULL) return bytes(NULL, 0);
    jsize length = (*env)->GetArrayLength(env, input);
    if (length == 0) return bytes(NULL, 0);
    *borrowed = (*env)->GetByteArrayElements(env, input, NULL);
    return *borrowed == NULL ? bytes(NULL, 0) : bytes((const uint8_t *)*borrowed, (size_t)length);
}

static jlong open_host(JNIEnv *env, const LxHostConfig *config, const LxHostDistributionV1 *distribution) {
    if ((*env)->ExceptionCheck(env)) return 0;
    struct lx_host *host = NULL;
    LxStatus status = distribution == NULL ? lx_host_create(config, &host)
                                          : lx_host_create_v1(config, distribution, &host);
    if (status == Ok) status = lx_host_set_learning_enabled(host, 0);
    if (status != Ok || host == NULL) {
        if (host != NULL) lx_host_destroy(host);
        fail(env, "Open dictionary", status);
        return 0;
    }
    return (jlong)(intptr_t)host;
}

JNIEXPORT jlong JNICALL Java_dev_lingxi_android_NativeIme_create(
    JNIEnv *env, jobject self, jbyteArray path, jint scheme, jbyteArray learn_dir
) {
    (void)self;
    jbyte *borrowed_path = NULL;
    jbyte *borrowed_dir = NULL;
    LxHostConfig config = {
        .size = sizeof(LxHostConfig),
        .version = LX_HOST_CONFIG_VERSION,
        .dict_path = borrow_array(env, path, &borrowed_path),
        .learn_dir = borrow_array(env, learn_dir, &borrowed_dir),
        .page_size = 6,
        .scheme = (uint32_t)scheme,
        .jianpin_enabled = 1,
        .max_candidates = LX_MAX_CANDIDATES_LIMIT,
        .english_candidates_enabled = 1,
        .emoji_candidates_enabled = 1,
    };
    jlong handle = open_host(env, &config, NULL);
    if (borrowed_path != NULL) (*env)->ReleaseByteArrayElements(env, path, borrowed_path, JNI_ABORT);
    if (borrowed_dir != NULL) (*env)->ReleaseByteArrayElements(env, learn_dir, borrowed_dir, JNI_ABORT);
    return handle;
}

typedef struct BorrowedArray {
    jbyteArray array;
    jbyte *data;
} BorrowedArray;

static LxBytes borrow(JNIEnv *env, BorrowedArray *buffer, jbyteArray array) {
    buffer->array = array;
    return (*env)->ExceptionCheck(env) ? bytes(NULL, 0) : borrow_array(env, array, &buffer->data);
}

static void release(JNIEnv *env, BorrowedArray buffer) {
    if (buffer.data != NULL) (*env)->ReleaseByteArrayElements(env, buffer.array, buffer.data, JNI_ABORT);
}

JNIEXPORT jlong JNICALL Java_dev_lingxi_android_NativeIme_createDistribution(
    JNIEnv *env, jobject self, jbyteArray base, jbyteArray root, jbyteArray manifest, jbyteArray release_id,
    jint scheme, jbyteArray learn_dir, jobjectArray fields, jlongArray metadata, jobjectArray excluded
) {
    (void)self;
    enum { max_resources = 64, fields_per_resource = 4, max_sidecars = 64 };
    jsize field_count = (*env)->GetArrayLength(env, fields);
    if (field_count == 0 || field_count > max_resources * fields_per_resource ||
        field_count % fields_per_resource != 0 || (*env)->GetArrayLength(env, metadata) != field_count) {
        fail(env, "Invalid release metadata", InvalidArgument);
        return 0;
    }
    /* Pairs of resource ID and official path. */
    jsize excluded_count = (*env)->GetArrayLength(env, excluded);
    if (excluded_count % 2 != 0 || excluded_count > max_sidecars * 2) {
        fail(env, "Invalid excluded extensions", InvalidArgument);
        return 0;
    }
    if ((*env)->PushLocalFrame(env, field_count + excluded_count) != 0) return 0;
    BorrowedArray inputs[5] = {0};
    BorrowedArray values[max_resources * fields_per_resource] = {0};
    LxHostVerificationReceiptV1 receipts[max_resources] = {0};
    BorrowedArray exclusions[max_sidecars * 2] = {0};
    LxHostSidecarV1 sidecars[max_sidecars] = {0};
    jlong numeric[max_resources * fields_per_resource];
    (*env)->GetLongArrayRegion(env, metadata, 0, field_count, numeric);
    LxHostConfig config = {
        .size = sizeof(LxHostConfig), .version = LX_HOST_CONFIG_VERSION,
        .learn_dir = borrow(env, &inputs[0], learn_dir), .scheme = (uint32_t)scheme,
        .dict_path = borrow(env, &inputs[4], base), .page_size = 6, .jianpin_enabled = 1,
        .max_candidates = LX_MAX_CANDIDATES_LIMIT,
        .english_candidates_enabled = 1,
        .emoji_candidates_enabled = 1,
    };
    LxHostDistributionV1 distribution = {
        .size = sizeof(LxHostDistributionV1), .version = 1,
        .distribution_root = borrow(env, &inputs[1], root),
        .manifest_bytes = borrow(env, &inputs[2], manifest),
        .active_release_id = borrow(env, &inputs[3], release_id),
        .receipts = receipts, .receipts_count = (uint32_t)(field_count / fields_per_resource),
        .sidecars = sidecars,
    };
    for (uint32_t i = 0; i < distribution.receipts_count && !(*env)->ExceptionCheck(env); ++i) {
        uint32_t offset = i * fields_per_resource;
        LxBytes fields_at_index[fields_per_resource];
        for (uint32_t field = 0; field < fields_per_resource && !(*env)->ExceptionCheck(env); ++field) {
            jbyteArray value = (*env)->GetObjectArrayElement(env, fields, (jsize)(offset + field));
            fields_at_index[field] = borrow(env, &values[offset + field], value);
        }
        if ((*env)->ExceptionCheck(env)) break;
        jlong role = numeric[offset + 3];
        if (numeric[offset] <= 0 || numeric[offset + 1] < 0 || numeric[offset + 2] < 0 ||
            numeric[offset + 2] >= 1000000000 || (role != 0 && role != 2 && role != 3 && role != 6) ||
            (role != 0 && distribution.sidecars_count == max_sidecars)) {
            fail(env, "Invalid release receipt", InvalidArgument);
            break;
        }
        receipts[i] = (LxHostVerificationReceiptV1){
            .resource_id = fields_at_index[0], .release_id = distribution.active_release_id,
            .relative_path = fields_at_index[1], .sha256 = fields_at_index[2],
            .byte_length = (uint64_t)numeric[offset], .modified_seconds = (uint64_t)numeric[offset + 1],
            .modified_nanoseconds = (uint32_t)numeric[offset + 2],
        };
        if (role != 0) sidecars[distribution.sidecars_count++] = (LxHostSidecarV1){
            .resource_id = fields_at_index[0], .path = fields_at_index[3], .role = (uint32_t)role,
        };
    }
    for (jsize i = 0; i < excluded_count && !(*env)->ExceptionCheck(env); i += 2) {
        if (distribution.sidecars_count == max_sidecars) {
            fail(env, "Invalid excluded extensions", InvalidArgument);
            break;
        }
        LxBytes pair[2];
        for (jsize field = 0; field < 2 && !(*env)->ExceptionCheck(env); ++field) {
            jbyteArray value = (*env)->GetObjectArrayElement(env, excluded, i + field);
            pair[field] = borrow(env, &exclusions[i + field], value);
        }
        if ((*env)->ExceptionCheck(env)) break;
        sidecars[distribution.sidecars_count++] = (LxHostSidecarV1){
            .resource_id = pair[0], .path = pair[1], .role = LX_HOST_SIDECAR_EXCLUDED_OFFICIAL_EXTENSION,
        };
    }
    jlong handle = (*env)->ExceptionCheck(env) ? 0 : open_host(env, &config, &distribution);
    for (jsize i = 0; i < field_count; ++i) release(env, values[i]);
    for (jsize i = 0; i < excluded_count; ++i) release(env, exclusions[i]);
    for (size_t i = 0; i < sizeof(inputs) / sizeof(inputs[0]); ++i) release(env, inputs[i]);
    (*env)->PopLocalFrame(env, NULL);
    return handle;
}

JNIEXPORT jlongArray JNICALL Java_dev_lingxi_android_NativeIme_modificationTime(
    JNIEnv *env, jobject self, jbyteArray path
) {
    (void)self;
    jsize length = (*env)->GetArrayLength(env, path);
    char filename[4096];
    if (length <= 0 || (size_t)length >= sizeof(filename)) {
        fail(env, "Invalid resource path", InvalidArgument);
        return NULL;
    }
    (*env)->GetByteArrayRegion(env, path, 0, length, (jbyte *)filename);
    if ((*env)->ExceptionCheck(env)) return NULL;
    filename[length] = '\0';
    struct stat file;
    if (stat(filename, &file) != 0) {
        fail(env, "Read resource modification time", NotFound);
        return NULL;
    }
    const jlong modified[] = {file.st_mtim.tv_sec, file.st_mtim.tv_nsec};
    jlongArray result = (*env)->NewLongArray(env, 2);
    if (result != NULL) (*env)->SetLongArrayRegion(env, result, 0, 2, modified);
    return result;
}

typedef struct JavaStrings {
    jclass type;
    jmethodID constructor;
    jstring utf8;
} JavaStrings;

static jstring make_string(JNIEnv *env, JavaStrings strings, LxBytes text) {
    if (text.len == 0) return (*env)->NewStringUTF(env, "");
    if (text.ptr == NULL || text.len > INT32_MAX) {
        fail(env, "Invalid UTF-8 frame field", InvalidArgument);
        return NULL;
    }
    jbyteArray data = (*env)->NewByteArray(env, (jsize)text.len);
    if (data == NULL) return NULL;
    (*env)->SetByteArrayRegion(env, data, 0, (jsize)text.len, (const jbyte *)text.ptr);
    jstring result = NULL;
    if (!(*env)->ExceptionCheck(env)) {
        result = (*env)->NewObject(env, strings.type, strings.constructor, data, strings.utf8);
    }
    (*env)->DeleteLocalRef(env, data);
    return result;
}

static jstring preedit_text(JNIEnv *env, JavaStrings strings, const LxFrame *frame, bool raw) {
    size_t length = 0;
    for (uint32_t i = 0; i < frame->preedit_count; ++i) {
        const LxPreedit *entry = &frame->preedit_ptr[i];
        if (!raw || entry->kind != LX_PREEDIT_KIND_COMMITTED) length += entry->text.len;
    }
    if (length == 0) return (*env)->NewStringUTF(env, "");
    if (length > INT32_MAX) {
        fail(env, "Invalid preedit length", InvalidArgument);
        return NULL;
    }
    uint8_t *output = malloc(length);
    if (output == NULL) {
        fail(env, "Copy preedit", Internal);
        return NULL;
    }
    size_t offset = 0;
    for (uint32_t i = 0; i < frame->preedit_count; ++i) {
        const LxPreedit *entry = &frame->preedit_ptr[i];
        if ((raw && entry->kind == LX_PREEDIT_KIND_COMMITTED) || entry->text.len == 0) continue;
        memcpy(output + offset, entry->text.ptr, entry->text.len);
        offset += entry->text.len;
    }
    jstring result = make_string(env, strings, bytes(output, length));
    free(output);
    return result;
}

static jobjectArray choices(JNIEnv *env, JavaStrings strings, const LxFrame *frame, bool pinyin) {
    uint32_t count = pinyin ? frame->pinyin_choices_count : frame->candidate_count;
    jobjectArray output = (*env)->NewObjectArray(env, (jsize)count, strings.type, NULL);
    if (output == NULL) return NULL;
    for (uint32_t index = 0; index < count; ++index) {
        LxBytes value = pinyin ? frame->pinyin_choices_ptr[index].text : frame->candidates_ptr[index].text;
        jstring text = make_string(env, strings, value);
        if (text == NULL) return NULL;
        (*env)->SetObjectArrayElement(env, output, (jsize)index, text);
        (*env)->DeleteLocalRef(env, text);
        if ((*env)->ExceptionCheck(env)) return NULL;
    }
    return output;
}

JNIEXPORT jobject JNICALL Java_dev_lingxi_android_NativeIme_process(
    JNIEnv *env, jobject self, jlong handle, jint kind, jint argument, jlong uptime
) {
    (void)self;
    struct lx_host *host = (struct lx_host *)(intptr_t)handle;
    const LxEvent event = {
        .size = sizeof(LxEvent), .version = LX_ABI_VERSION,
        .kind = (uint32_t)kind, .now_ms = (uint64_t)uptime,
        .arg0 = kind == LX_EV_MOVE_PAGE ? 0 : (uint64_t)(int64_t)argument,
        .arg1 = kind == LX_EV_MOVE_PAGE ? (uint64_t)(int64_t)argument : 0,
    };
    const LxFrame *frame = NULL;
    uint32_t intent = kind == LX_EV_SELECT ? LX_SELECTION_INTENT_EXPLICIT : LX_SELECTION_INTENT_PASSIVE;
    uint64_t selection_token = 0;
    LxStatus status = lx_host_process_deferred(host, &event, intent, &frame, &selection_token);
    if (status != Ok || frame == NULL) {
        fail(env, "Process input", status);
        return NULL;
    }
    if (frame->size != sizeof(LxFrame) || frame->version != LX_ABI_VERSION ||
        frame->error_code != 0 || frame->candidate_stride != sizeof(LxCandidate) ||
        frame->candidate_abi_version != LX_CANDIDATE_ABI_VERSION ||
        (frame->pinyin_choices_count != 0 && frame->pinyin_choices_stride != sizeof(LxPinyinChoice)) ||
        frame->candidate_count > LX_MAX_CANDIDATES_LIMIT || frame->pinyin_choices_count > LX_MAX_CANDIDATES_LIMIT) {
        fail(env, "Invalid engine frame", frame->error_code);
        return NULL;
    }

    JavaStrings strings = {.type = (*env)->FindClass(env, "java/lang/String")};
    if (strings.type == NULL) return NULL;
    strings.constructor = (*env)->GetMethodID(env, strings.type, "<init>", "([BLjava/lang/String;)V");
    if (strings.constructor == NULL) return NULL;
    strings.utf8 = (*env)->NewStringUTF(env, "UTF-8");
    if (strings.utf8 == NULL) return NULL;
    jstring preedit = preedit_text(env, strings, frame, false);
    if (preedit == NULL) return NULL;
    jstring raw = preedit_text(env, strings, frame, true);
    if (raw == NULL) return NULL;
    jstring committed = frame->commit.len == 0 ? NULL : make_string(env, strings, frame->commit);
    if ((*env)->ExceptionCheck(env)) return NULL;
    jobjectArray candidates = choices(env, strings, frame, false);
    if (candidates == NULL) return NULL;
    jobjectArray pinyin = choices(env, strings, frame, true);
    if (pinyin == NULL) return NULL;

    jlong session = (jlong)frame->session_id;
    jlong generation = (jlong)frame->generation;
    jint start = (jint)frame->window_start;
    jboolean more = frame->has_more != 0;
    jboolean active = frame->preedit_count != 0;
    // The display call invalidates the borrowed frame. Everything above is already owned.
    LxBytes display_bytes = {0};
    status = lx_host_display_pinyin(host, (uint64_t)generation, &display_bytes);
    if (status != Ok) {
        fail(env, "Read display pinyin", status);
        return NULL;
    }
    jstring display = make_string(env, strings, display_bytes);
    if (display == NULL) return NULL;
    LxAuxiliaryView auxiliary = {0};
    status = lx_host_auxiliary_view(host, (uint64_t)generation, &auxiliary);
    if (status != Ok || auxiliary.size != sizeof(LxAuxiliaryView) || auxiliary.version != LX_AUXILIARY_VERSION) {
        fail(env, "Read auxiliary state", status);
        return NULL;
    }
    jboolean auxiliary_active = (auxiliary.flags & LX_AUXILIARY_ACTIVE) != 0;
    jboolean auxiliary_available = (auxiliary.flags & LX_AUXILIARY_AVAILABLE) != 0;
    const uint8_t trigger = (uint8_t)auxiliary.trigger;
    // The code is borrowed until the next call on the host; copy it first.
    jstring auxiliary_code = make_string(env, strings, auxiliary.code);
    if (auxiliary_code == NULL) return NULL;
    uint8_t accepts_trigger = 0;
    status = lx_host_can_accept_input_key(host, trigger, &accepts_trigger);
    if (status != Ok) {
        fail(env, "Read trigger state", status);
        return NULL;
    }
    jclass type = (*env)->FindClass(env, "dev/lingxi/android/InputFrame");
    if (type == NULL) return NULL;
    jmethodID constructor = (*env)->GetMethodID(env, type, "<init>",
        "(JJLjava/lang/String;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;"
        "[Ljava/lang/String;[Ljava/lang/String;IZZZZLjava/lang/String;ZJ)V");
    if (constructor == NULL) return NULL;
    return (*env)->NewObject(env, type, constructor, session, generation, preedit, raw, display, committed,
        candidates, pinyin, start, more, active, auxiliary_active, auxiliary_available, auxiliary_code,
        (jboolean)(accepts_trigger != 0), (jlong)selection_token);
}

/* A null path unloads the table. A table the core rejects leaves the previous one and the settings in place. */
JNIEXPORT jint JNICALL Java_dev_lingxi_android_NativeIme_setAuxiliary(
    JNIEnv *env, jobject self, jlong handle, jboolean enabled, jint trigger, jbyteArray table_path, jint rule
) {
    (void)self;
    struct lx_host *host = (struct lx_host *)(intptr_t)handle;
    jbyte *borrowed = NULL;
    LxBytes path = borrow_array(env, table_path, &borrowed);
    if ((*env)->ExceptionCheck(env)) return Internal;
    LxAuxiliaryImportStats stats = {0};
    LxStatus status = lx_host_load_auxiliary_table(host, path, (uint32_t)rule, &stats);
    if (borrowed != NULL) (*env)->ReleaseByteArrayElements(env, table_path, borrowed, JNI_ABORT);
    if (status != Ok) return (jint)status;
    const LxAuxiliaryConfig config = {
        .size = sizeof(LxAuxiliaryConfig), .version = LX_AUXILIARY_VERSION,
        .enabled = enabled == JNI_TRUE, .trigger = (uint32_t)trigger, .keep_empty = 1,
    };
    return (jint)lx_host_set_auxiliary_config(host, &config);
}

JNIEXPORT jint JNICALL Java_dev_lingxi_android_NativeIme_dictionaryEntryCount(
    JNIEnv *env, jobject self, jbyteArray path
) {
    (void)self;
    jbyte *borrowed = NULL;
    LxBytes input = borrow_array(env, path, &borrowed);
    if (borrowed == NULL) return 0;
    uint32_t count = 0;
    LxStatus status = lx_dictionary_entry_count(input, &count);
    (*env)->ReleaseByteArrayElements(env, path, borrowed, JNI_ABORT);
    if (status != Ok) fail(env, "lx_dictionary_entry_count", status);
    return (jint)count;
}

JNIEXPORT void JNICALL Java_dev_lingxi_android_NativeIme_setLearning(
    JNIEnv *env, jobject self, jlong handle, jboolean enabled
) {
    (void)self;
    struct lx_host *host = (struct lx_host *)(uintptr_t)handle;
    LxStatus status = lx_host_set_learning_enabled(host, enabled == JNI_TRUE ? 1 : 0);
    if (status != Ok) fail(env, "lx_host_set_learning_enabled", status);
}

JNIEXPORT jboolean JNICALL Java_dev_lingxi_android_NativeIme_finishSelection(
    JNIEnv *env, jobject self, jlong handle, jlong token, jboolean accepted
) {
    (void)env;
    (void)self;
    return lx_host_finish_selection((struct lx_host *)(intptr_t)handle, (uint64_t)token,
        accepted == JNI_TRUE ? 1 : 0) == Ok ? JNI_TRUE : JNI_FALSE;
}

JNIEXPORT void JNICALL Java_dev_lingxi_android_NativeIme_persist(JNIEnv *env, jobject self, jlong handle) {
    (void)self;
    struct lx_host *host = (struct lx_host *)(intptr_t)handle;
    LxStatus status = lx_host_persist(host);
    if (status != Ok) fail(env, "Persist learning", status);
}

JNIEXPORT void JNICALL Java_dev_lingxi_android_NativeIme_destroy(JNIEnv *env, jobject self, jlong handle) {
    (void)env;
    (void)self;
    lx_host_destroy((struct lx_host *)(intptr_t)handle);
}
