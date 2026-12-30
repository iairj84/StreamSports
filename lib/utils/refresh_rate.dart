/// Display refresh-rate target for one Multiview stream, matching native
/// DisplayModePolicy: 50/60 Hz families only, never resolution. Null leaves the
/// display alone.
double? multiviewRefreshTarget(double fps) {
  if (fps <= 0) return null;
  const rates = [23.976, 24.0, 25.0, 29.97, 30.0, 50.0, 59.94, 60.0];
  var best = 0.0;
  var bestDelta = double.infinity;
  for (final rate in rates) {
    final delta = (rate - fps).abs();
    if (delta < bestDelta) {
      bestDelta = delta;
      best = rate;
    }
  }
  if (bestDelta > 1.0) return null;
  if (best == 25.0 || best == 50.0) return 50.0;
  if (best == 29.97 || best == 59.94) return 59.94;
  if (best == 30.0 || best == 60.0) return 60.0;
  return null;
}
