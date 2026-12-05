{
  default = "default";
  full = "full";
  encodersgpl = "encodersgpl";
  # GPL filters + all decoders, no encoders. Built for TrollStore/self-use:
  # loudnorm/eq/hue/unsharp/alimiter/... live in FFmpeg's GPL libavfilter
  # sources, so they only exist when configure gets --enable-gpl.
  gplfull = "gplfull";
}
