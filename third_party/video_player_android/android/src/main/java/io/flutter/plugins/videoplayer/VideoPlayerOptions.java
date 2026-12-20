// Copyright 2013 The Flutter Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

package io.flutter.plugins.videoplayer;

import android.view.SurfaceHolder;
import androidx.annotation.NonNull;
import androidx.annotation.Nullable;

public class VideoPlayerOptions {
  public boolean mixWithOthers;

  /**
   * Native Multiview tile output: bound before prepare instead of the texture surface. Set by
   * VideoPlayerPlugin.createForTextureView only for players claimed by MultiviewTiles.
   */
  @Nullable public SurfaceHolder nativeSurfaceHolder;

  /**
   * The duration of the back buffer in milliseconds, used to configure ExoPlayer's load control.
   */
  @Nullable public Long backBufferDurationMs;

  /**
   * ExoPlayer load-control overrides for the main player, in milliseconds. Null keeps the values
   * that player is tuned with.
   */
  @Nullable public Long minBufferMs;

  @Nullable public Long maxBufferMs;
  @Nullable public Long bufferForPlaybackMs;
  @Nullable public Long bufferForPlaybackAfterRebufferMs;

  public VideoPlayerOptions() {}

  /** Copy constructor to ensure all options are reliably copied. */
  public VideoPlayerOptions(@NonNull VideoPlayerOptions other) {
    this.mixWithOthers = other.mixWithOthers;
    this.nativeSurfaceHolder = other.nativeSurfaceHolder;
    this.backBufferDurationMs = other.backBufferDurationMs;
    this.minBufferMs = other.minBufferMs;
    this.maxBufferMs = other.maxBufferMs;
    this.bufferForPlaybackMs = other.bufferForPlaybackMs;
    this.bufferForPlaybackAfterRebufferMs = other.bufferForPlaybackAfterRebufferMs;
  }
}
