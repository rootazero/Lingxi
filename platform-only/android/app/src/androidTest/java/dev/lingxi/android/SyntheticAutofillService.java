package dev.lingxi.android;

import android.app.PendingIntent;
import android.app.assist.AssistStructure;
import android.app.slice.Slice;
import android.app.slice.SliceSpec;
import android.content.Intent;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.os.CancellationSignal;
import android.os.ResultReceiver;
import android.os.Handler;
import android.os.Looper;
import android.service.autofill.AutofillService;
import android.service.autofill.Dataset;
import android.service.autofill.FillCallback;
import android.service.autofill.FillContext;
import android.service.autofill.FillRequest;
import android.service.autofill.FillResponse;
import android.service.autofill.InlinePresentation;
import android.service.autofill.SaveCallback;
import android.service.autofill.SaveRequest;
import android.view.autofill.AutofillId;
import android.view.autofill.AutofillValue;
import android.view.inputmethod.InlineSuggestionsRequest;
import android.widget.RemoteViews;

import java.util.Collections;
import java.util.List;

/** Runs in the test APK's own process, without the target APK's Kotlin runtime. */
@SuppressWarnings("deprecation")
public final class SyntheticAutofillService extends AutofillService {
    static final String EDITOR = "dev.lingxi.testeditor";
    static final String FILL_READY = "dev.lingxi.android.test.FILL_READY";
    static final String RELEASE = "release";
    static final String VALUE = "lingxi-qa-42";

    @Override public void onFillRequest(FillRequest request, CancellationSignal cancellation,
                                        FillCallback callback) {
        if (cancellation.isCanceled()) return;
        FillResponse response = Build.VERSION.SDK_INT >= 30 ? responseFor(request) : null;
        if (response == null) {
            callback.onSuccess(null);
            return;
        }
        // The instrumentation and this service run in separate processes. Give the
        // test one release handle for this request only, without sending field data.
        ResultReceiver release = new ResultReceiver(new Handler(Looper.getMainLooper())) {
            private boolean delivered;

            @Override protected void onReceiveResult(int resultCode, Bundle data) {
                if (delivered || cancellation.isCanceled()) return;
                delivered = true;
                callback.onSuccess(response);
            }
        };
        sendBroadcast(new Intent(FILL_READY).setPackage("dev.lingxi.android")
                .addFlags(Intent.FLAG_RECEIVER_FOREGROUND).putExtra(RELEASE, release));
    }

    private FillResponse responseFor(FillRequest request) {
        InlineSuggestionsRequest inline = request.getInlineSuggestionsRequest();
        if (inline == null || inline.getInlinePresentationSpecs().isEmpty()) return null;
        List<FillContext> contexts = request.getFillContexts();
        if (contexts.isEmpty()) return null;
        FillContext context = contexts.get(contexts.size() - 1);
        AssistStructure structure = context.getStructure();
        if (structure.getActivityComponent() == null
                || !EDITOR.equals(structure.getActivityComponent().getPackageName())) return null;
        AutofillId id = context.getFocusedId();
        if (id == null) return null;

        InlinePresentation presentation = new InlinePresentation(
                suggestion(), inline.getInlinePresentationSpecs().get(0), false);
        RemoteViews menu = new RemoteViews(getPackageName(), android.R.layout.simple_list_item_1);
        menu.setTextViewText(android.R.id.text1, "QA menu");
        Dataset dataset = new Dataset.Builder()
                .setValue(id, AutofillValue.forText(VALUE), menu, presentation).build();
        return new FillResponse.Builder().addDataset(dataset).build();
    }

    // AndroidX InlineSuggestionUi V1 wire format, using the platform Slice API.
    private Slice suggestion() {
        PendingIntent attribution = PendingIntent.getActivity(this, 0,
                new Intent().setClassName(EDITOR, EDITOR + ".TestEditorActivity"),
                PendingIntent.FLAG_IMMUTABLE);
        Slice.Builder slice = new Slice.Builder(Uri.parse("inline.slice://lingxi.test/qa"),
                new SliceSpec("androidx.autofill.inline.ui.version:v1", 1));
        slice.addText("QA 42", null, Collections.singletonList("inline_title"));
        slice.addText("QA 42", null, Collections.singletonList("inline_content_description"));
        slice.addAction(attribution, new Slice.Builder(slice)
                .addHints(Collections.singletonList("inline_attribution")).build(), null);
        return slice.build();
    }

    @Override public void onSaveRequest(SaveRequest request, SaveCallback callback) {
        callback.onSuccess();
    }
}
