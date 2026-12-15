import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

/// Pure-Dart Riffusion spectrogram-to-WAV audio synthesizer.
///
/// Converts a Stable Diffusion 1.5 Riffusion spectrogram image (RGB bytes)
/// into a playable 16-bit PCM WAV file using inverse Mel projection and
/// Griffin-Lim phase reconstruction inside a background isolate.
class SpectrogramAudioSynthesizer {
  static const int sampleRate = 22050;
  static const int nFft = 1024;
  static const int hopLength = 256;
  static const int nFreqBins = nFft ~/ 2 + 1; // 513
  static const int melBins = 128;
  static const double minFreqHz = 20.0;
  static const double maxFreqHz = 10000.0;

  /// Runs spectrogram -> WAV synthesis off the UI thread.
  static Future<Uint8List> synthesizeWavFromRgb({
    required Uint8List rgbBytes,
    required int width,
    required int height,
    int griffinLimIterations = 12,
  }) {
    final copy = Uint8List.fromList(rgbBytes);
    return Isolate.run(
      () => _synthesizeSync(
        rgbBytes: copy,
        width: width,
        height: height,
        iterations: griffinLimIterations,
      ),
    );
  }

  static Uint8List _synthesizeSync({
    required Uint8List rgbBytes,
    required int width,
    required int height,
    required int iterations,
  }) {
    if (width <= 0 || height <= 0 || rgbBytes.length < width * height * 3) {
      return _encodeWavPcm16(Float64List(sampleRate), sampleRate);
    }

    // Resample horizontally to <= 384 frames (~4.45s at 22050 Hz, hop 256)
    // so Griffin-Lim finishes in ~1 second on mobile CPUs.
    final numFrames = width.clamp(64, 384);
    final melSpec = List<Float64List>.generate(
      numFrames,
      (_) => Float64List(melBins),
    );

    // Riffusion encodes loud energy as dark pixels (0) and silence as white (255),
    // with high frequencies at the top (y = 0) and low frequencies at the bottom.
    for (var t = 0; t < numFrames; t++) {
      final srcX = ((t * width) / numFrames).floor().clamp(0, width - 1);
      final col = melSpec[t];
      for (var m = 0; m < melBins; m++) {
        // Flip vertically: mel bin 0 = lowest freq = bottom of image.
        final frac = 1.0 - (m / (melBins - 1));
        final srcY = (frac * (height - 1)).round().clamp(0, height - 1);
        final idx = (srcY * width + srcX) * 3;
        final lum = (0.299 * rgbBytes[idx] +
                0.587 * rgbBytes[idx + 1] +
                0.114 * rgbBytes[idx + 2]) /
            255.0;
        final inverted = (1.0 - lum).clamp(0.0, 1.0);
        // Convert Riffusion visual intensity into power-scaled amplitude.
        col[m] = inverted * inverted * 4.0;
      }
    }

    // Project Mel bins -> linear STFT frequency bins via triangular mel weights.
    final melToLinear = _buildMelToLinearMap();
    final targetMag = List<Float64List>.generate(
      numFrames,
      (_) => Float64List(nFreqBins),
    );
    for (var t = 0; t < numFrames; t++) {
      final melCol = melSpec[t];
      final linCol = targetMag[t];
      for (var k = 0; k < nFreqBins; k++) {
        final mapping = melToLinear[k];
        if (mapping == null) continue;
        linCol[k] = melCol[mapping.binA] * mapping.weightA +
            melCol[mapping.binB] * mapping.weightB;
      }
      // Remove DC offset.
      linCol[0] = 0.0;
    }

    // Hann window
    final window = Float64List(nFft);
    for (var i = 0; i < nFft; i++) {
      window[i] = 0.5 * (1.0 - math.cos(2.0 * math.pi * i / nFft));
    }

    // Initialize phases deterministically for consistent Griffin-Lim convergence.
    final rng = math.Random(42);
    final phaseReal = List<Float64List>.generate(
      numFrames,
      (t) {
        final arr = Float64List(nFreqBins);
        for (var k = 0; k < nFreqBins; k++) {
          arr[k] = math.cos(rng.nextDouble() * 2.0 * math.pi);
        }
        return arr;
      },
    );
    final phaseImag = List<Float64List>.generate(
      numFrames,
      (t) {
        final arr = Float64List(nFreqBins);
        for (var k = 0; k < nFreqBins; k++) {
          final r = phaseReal[t][k];
          final s = math.sqrt((1.0 - r * r).clamp(0.0, 1.0));
          arr[k] = rng.nextBool() ? s : -s;
        }
        return arr;
      },
    );

    final outLength = (numFrames - 1) * hopLength + nFft;
    final signal = Float64List(outLength);
    final windowSum = Float64List(outLength);
    final re = Float64List(nFft);
    final im = Float64List(nFft);
    final fft = _Radix2Fft(nFft);

    // Precompute overlap-add window energy denominator once.
    for (var t = 0; t < numFrames; t++) {
      final offset = t * hopLength;
      for (var i = 0; i < nFft; i++) {
        final w = window[i];
        windowSum[offset + i] += w * w;
      }
    }

    // Griffin-Lim loop: IFFT overlap-add -> FFT -> enforce target magnitude.
    for (var iter = 0; iter < iterations; iter++) {
      signal.fillRange(0, outLength, 0.0);

      for (var t = 0; t < numFrames; t++) {
        final mag = targetMag[t];
        final pR = phaseReal[t];
        final pI = phaseImag[t];

        re[0] = mag[0] * pR[0];
        im[0] = 0.0;
        re[nFft ~/ 2] = mag[nFft ~/ 2] * pR[nFft ~/ 2];
        im[nFft ~/ 2] = 0.0;

        for (var k = 1; k < nFft ~/ 2; k++) {
          final r = mag[k] * pR[k];
          final g = mag[k] * pI[k];
          re[k] = r;
          im[k] = g;
          re[nFft - k] = r;
          im[nFft - k] = -g;
        }

        fft.inverse(re, im);

        final offset = t * hopLength;
        for (var i = 0; i < nFft; i++) {
          signal[offset + i] += re[i] * window[i];
        }
      }

      for (var i = 0; i < outLength; i++) {
        final denom = windowSum[i];
        if (denom > 1e-8) {
          signal[i] /= denom;
        }
      }

      if (iter == iterations - 1) break;

      // Re-analyze signal with STFT to update consistent phase estimates.
      for (var t = 0; t < numFrames; t++) {
        final offset = t * hopLength;
        for (var i = 0; i < nFft; i++) {
          re[i] = signal[offset + i] * window[i];
          im[i] = 0.0;
        }
        fft.forward(re, im);

        final pR = phaseReal[t];
        final pI = phaseImag[t];
        for (var k = 0; k < nFreqBins; k++) {
          final m = math.sqrt(re[k] * re[k] + im[k] * im[k]);
          if (m > 1e-8) {
            pR[k] = re[k] / m;
            pI[k] = im[k] / m;
          }
        }
      }
    }

    // Apply gentle 25ms fade-in/fade-out to avoid clicks.
    final fadeSamples = (sampleRate * 0.025).round().clamp(1, outLength ~/ 4);
    for (var i = 0; i < fadeSamples; i++) {
      final gain = i / fadeSamples;
      signal[i] *= gain;
      signal[outLength - 1 - i] *= gain;
    }

    return _encodeWavPcm16(signal, sampleRate);
  }

  static double _hzToMel(double hz) =>
      2595.0 * (math.log(1.0 + hz / 700.0) / math.ln10);

  static List<_MelMapping?> _buildMelToLinearMap() {
    final minMel = _hzToMel(minFreqHz);
    final maxMel = _hzToMel(maxFreqHz);
    const nyquist = sampleRate / 2.0;
    final out = List<_MelMapping?>.filled(nFreqBins, null);

    for (var k = 0; k < nFreqBins; k++) {
      final hz = (k * nyquist) / (nFreqBins - 1);
      if (hz < minFreqHz || hz > maxFreqHz) continue;
      final mel = _hzToMel(hz);
      final pos = ((mel - minMel) / (maxMel - minMel)) * (melBins - 1);
      final binA = pos.floor().clamp(0, melBins - 1);
      final binB = (binA + 1).clamp(0, melBins - 1);
      final frac = (pos - binA).clamp(0.0, 1.0);
      out[k] = _MelMapping(binA, 1.0 - frac, binB, frac);
    }
    return out;
  }

  static Uint8List _encodeWavPcm16(Float64List samples, int sr) {
    var peak = 0.0;
    for (var i = 0; i < samples.length; i++) {
      final a = samples[i].abs();
      if (a > peak) peak = a;
    }
    final scale = peak > 1e-8 ? (30000.0 / peak) : 0.0;

    final dataSize = samples.length * 2;
    final buffer = ByteData(44 + dataSize);

    // RIFF header
    buffer.setUint32(0, 0x52494646, Endian.big); // "RIFF"
    buffer.setUint32(4, 36 + dataSize, Endian.little);
    buffer.setUint32(8, 0x57415645, Endian.big); // "WAVE"

    // fmt chunk
    buffer.setUint32(12, 0x666d7420, Endian.big); // "fmt "
    buffer.setUint32(16, 16, Endian.little); // PCM chunk size
    buffer.setUint16(20, 1, Endian.little); // PCM format
    buffer.setUint16(22, 1, Endian.little); // Mono
    buffer.setUint32(24, sr, Endian.little); // Sample rate
    buffer.setUint32(28, sr * 2, Endian.little); // Byte rate
    buffer.setUint16(32, 2, Endian.little); // Block align
    buffer.setUint16(34, 16, Endian.little); // Bits per sample

    // data chunk
    buffer.setUint32(36, 0x64617461, Endian.big); // "data"
    buffer.setUint32(40, dataSize, Endian.little);

    for (var i = 0; i < samples.length; i++) {
      final v = (samples[i] * scale).round().clamp(-32767, 32767);
      buffer.setInt16(44 + i * 2, v, Endian.little);
    }

    return buffer.buffer.asUint8List();
  }
}

class _MelMapping {
  final int binA;
  final double weightA;
  final int binB;
  final double weightB;
  const _MelMapping(this.binA, this.weightA, this.binB, this.weightB);
}

class _Radix2Fft {
  final int n;
  late final Int32List _bitRev;
  late final Float64List _cosTable;
  late final Float64List _sinTable;

  _Radix2Fft(this.n) {
    final bits = (math.log(n) / math.ln2).round();
    _bitRev = Int32List(n);
    for (var i = 0; i < n; i++) {
      var x = i;
      var rev = 0;
      for (var b = 0; b < bits; b++) {
        rev = (rev << 1) | (x & 1);
        x >>= 1;
      }
      _bitRev[i] = rev;
    }
    _cosTable = Float64List(n ~/ 2);
    _sinTable = Float64List(n ~/ 2);
    for (var i = 0; i < n ~/ 2; i++) {
      final angle = -2.0 * math.pi * i / n;
      _cosTable[i] = math.cos(angle);
      _sinTable[i] = math.sin(angle);
    }
  }

  void forward(Float64List re, Float64List im) => _transform(re, im, false);

  void inverse(Float64List re, Float64List im) {
    _transform(re, im, true);
    final invN = 1.0 / n;
    for (var i = 0; i < n; i++) {
      re[i] *= invN;
      im[i] *= invN;
    }
  }

  void _transform(Float64List re, Float64List im, bool invert) {
    for (var i = 0; i < n; i++) {
      final j = _bitRev[i];
      if (j > i) {
        final tr = re[i];
        re[i] = re[j];
        re[j] = tr;
        final ti = im[i];
        im[i] = im[j];
        im[j] = ti;
      }
    }

    for (var size = 2; size <= n; size <<= 1) {
      final half = size >> 1;
      final step = n ~/ size;
      for (var i = 0; i < n; i += size) {
        var idx = 0;
        for (var j = i; j < i + half; j++) {
          final cos = _cosTable[idx];
          final sin = invert ? -_sinTable[idx] : _sinTable[idx];
          final k = j + half;
          final tRe = re[k] * cos - im[k] * sin;
          final tIm = re[k] * sin + im[k] * cos;
          re[k] = re[j] - tRe;
          im[k] = im[j] - tIm;
          re[j] += tRe;
          im[j] += tIm;
          idx += step;
        }
      }
    }
  }
}
