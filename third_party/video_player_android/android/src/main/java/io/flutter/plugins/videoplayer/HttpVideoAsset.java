// Copyright 2013 The Flutter Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.
// Changed for StreamSports (2026): live MPEG-TS pause/rewind source, GPL-3.0.

package io.flutter.plugins.videoplayer;

import android.content.Context;
import androidx.annotation.NonNull;
import androidx.annotation.Nullable;
import androidx.annotation.OptIn;
import androidx.annotation.VisibleForTesting;
import androidx.media3.common.MediaItem;
import androidx.media3.common.MimeTypes;
import androidx.media3.common.util.UnstableApi;
import androidx.media3.datasource.DataSource;
import androidx.media3.datasource.DefaultDataSource;
import androidx.media3.datasource.DefaultHttpDataSource;
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory;
import androidx.media3.exoplayer.source.MediaSource;
import java.io.File;
import java.util.Map;

final class HttpVideoAsset extends VideoAsset {
  @NonNull private final StreamingFormat streamingFormat;
  @NonNull private final Map<String, String> httpHeaders;
  @Nullable private final String userAgent;
  /** Rolling live copy for progressive live streams; created with the media source factory. */
  @Nullable private Timeshift timeshift;

  HttpVideoAsset(
      @Nullable String assetUrl,
      @NonNull StreamingFormat streamingFormat,
      @NonNull Map<String, String> httpHeaders,
      @Nullable String userAgent) {
    super(assetUrl);
    this.streamingFormat = streamingFormat;
    this.httpHeaders = httpHeaders;
    this.userAgent = userAgent;
  }

  @NonNull
  @Override
  public MediaItem getMediaItem() {
    MediaItem.Builder builder = new MediaItem.Builder().setUri(assetUrl);
    String mimeType = null;
    switch (streamingFormat) {
      case SMOOTH:
        mimeType = MimeTypes.APPLICATION_SS;
        break;
      case DYNAMIC_ADAPTIVE:
        mimeType = MimeTypes.APPLICATION_MPD;
        break;
      case HTTP_LIVE:
        mimeType = MimeTypes.APPLICATION_M3U8;
        break;
    }
    if (mimeType != null) {
      builder.setMimeType(mimeType);
    }
    return builder.build();
  }

  @Nullable
  @Override
  public Timeshift timeshift() {
    return timeshift;
  }

  @NonNull
  @Override
  public MediaSource.Factory getMediaSourceFactory(@NonNull Context context) {
    return getMediaSourceFactory(context, new DefaultHttpDataSource.Factory());
  }

  /**
   * Returns a configured media source factory, starting at the provided factory.
   *
   * <p>This method is provided for ease of testing without making real HTTP calls.
   *
   * @param context application context.
   * @param initialFactory initial factory, to be configured.
   * @return configured factory, or {@code null} if not needed for this asset type.
   */
  @VisibleForTesting
  MediaSource.Factory getMediaSourceFactory(
      Context context, DefaultHttpDataSource.Factory initialFactory) {
    unstableUpdateDataSourceFactory(initialFactory, httpHeaders, userAgent);
    DataSource.Factory dataSourceFactory;
    if (streamingFormat == StreamingFormat.UNKNOWN) {
      File cacheDir = context.getCacheDir();
      if (cacheDir != null) {
        if (timeshift == null) {
          timeshift = new Timeshift(cacheDir, initialFactory);
        }
        final Timeshift copy = timeshift;
        // The live player reads through the copy source. Until Dart arms the copy it passes
        // every read straight to the configured HTTP factory; after arming it takes over the
        // player's open connection and serves the rolling copy from local storage/memory.
        DataSource.Factory live = () -> new TimeshiftDataSource(initialFactory, copy);
        dataSourceFactory = new DefaultDataSource.Factory(context, live);
      } else {
        dataSourceFactory = new DefaultDataSource.Factory(context, initialFactory);
      }
    } else {
      dataSourceFactory = new DefaultDataSource.Factory(context, initialFactory);
    }
    return new DefaultMediaSourceFactory(dataSourceFactory, liveCaptionExtractors());
  }

  /**
   * CEA-608 closed captions ride inside the video stream of a live MPEG-TS
   * channel, and TsExtractor only looks for them when the stream declares them, which IPTV
   * streams almost never do. Always expecting them gives every .ts stream a "CC" text track
   * (empty on channels without captions). HLS already
   * exposes undeclared CEA-608 by default.
   */
  @OptIn(markerClass = UnstableApi.class)
  private static LiveTsExtractors liveCaptionExtractors() {
    return new LiveTsExtractors();
  }

  // TODO: Migrate to stable API, see https://github.com/flutter/flutter/issues/147039.
  @OptIn(markerClass = UnstableApi.class)
  private static void unstableUpdateDataSourceFactory(
      @NonNull DefaultHttpDataSource.Factory factory,
      @NonNull Map<String, String> httpHeaders,
      @Nullable String userAgent) {
    factory.setUserAgent(userAgent).setAllowCrossProtocolRedirects(true);
    if (!httpHeaders.isEmpty()) {
      factory.setDefaultRequestProperties(httpHeaders);
    }
  }
}
