export interface ColorValue {
  red: number;
  green: number;
  blue: number;
}

export interface SampleRegion {
  x: number;
  y: number;
  width: number;
  height: number;
}

export interface ColorChange {
  sampledAt: number;
  detectedAt: number;
  baseline: ColorValue;
  current: ColorValue;
  difference: number;
}

export interface CameraEvent extends ColorChange {
  id: string;
  batchId: string;
  region: SampleRegion;
  threshold: number;
  consecutive: number;
  intervalMs: number;
  photoPath: string;
  baselinePath: string;
  confirmedAt: number | null;
  note: string;
}

export function validRegion(region: SampleRegion): boolean {
  return [region.x, region.y, region.width, region.height].every((value) => Number.isFinite(value)) &&
    region.x >= 0 && region.y >= 0 && region.width > 0 && region.height > 0 &&
    region.x + region.width <= 1.000001 && region.y + region.height <= 1.000001;
}

export function averageColor(pixels: Uint8Array, width: number, height: number, region: SampleRegion): ColorValue {
  if (!validRegion(region) || !Number.isInteger(width) || !Number.isInteger(height) ||
    width < 1 || height < 1 || pixels.length !== width * height * 4) {
    throw new Error('采样图像或观察区域无效');
  }
  const left = Math.min(width - 1, Math.floor(region.x * width));
  const top = Math.min(height - 1, Math.floor(region.y * height));
  const right = Math.min(width, Math.max(left + 1, Math.ceil((region.x + region.width) * width)));
  const bottom = Math.min(height, Math.max(top + 1, Math.ceil((region.y + region.height) * height)));
  let red = 0;
  let green = 0;
  let blue = 0;
  let count = 0;
  for (let y = top; y < bottom; y++) {
    for (let x = left; x < right; x++) {
      const offset = (y * width + x) * 4;
      if (pixels[offset + 3] === 0) {
        continue;
      }
      red += pixels[offset];
      green += pixels[offset + 1];
      blue += pixels[offset + 2];
      count++;
    }
  }
  if (!count) {
    throw new Error('观察区域没有有效像素');
  }
  return {
    red: red / count,
    green: green / count,
    blue: blue / count
  };
}

export function colorDifference(first: ColorValue, second: ColorValue): number {
  return Math.hypot(first.red - second.red, first.green - second.green, first.blue - second.blue) /
    (255 * Math.sqrt(3)) * 100;
}

export class ColorDetector {
  baseline: ColorValue;
  threshold: number;
  consecutive: number;
  hits: number = 0;
  private first: ColorChange | null = null;
  private lastTime: number = 0;
  private triggered: boolean = false;

  constructor(baseline: ColorValue, threshold: number, consecutive: number) {
    if (![baseline.red, baseline.green, baseline.blue].every((value) => Number.isFinite(value) && value >= 0 && value <= 255) ||
      !Number.isFinite(threshold) || threshold <= 0 || threshold > 100 ||
      !Number.isInteger(consecutive) || consecutive < 2 || consecutive > 10) {
      throw new Error('阈值需为 0～100 之间的正数，连续次数需为 2～10 的整数');
    }
    this.baseline = baseline;
    this.threshold = threshold;
    this.consecutive = consecutive;
  }

  resetPending(): void {
    this.hits = 0;
    this.first = null;
  }

  push(current: ColorValue, sampledAt: number, intervalMs: number): ColorChange | null {
    if (this.triggered) {
      return null;
    }
    if (!Number.isFinite(sampledAt) || sampledAt <= this.lastTime || !Number.isFinite(intervalMs) || intervalMs <= 0 ||
      ![current.red, current.green, current.blue].every((value) => Number.isFinite(value) && value >= 0 && value <= 255)) {
      throw new Error('采样时间或颜色无效');
    }
    if (this.lastTime && sampledAt - this.lastTime > intervalMs * 3) {
      this.resetPending();
    }
    this.lastTime = sampledAt;
    const difference = colorDifference(this.baseline, current);
    if (difference < this.threshold) {
      this.resetPending();
      return null;
    }
    if (!this.first) {
      this.first = {
        sampledAt: sampledAt,
        detectedAt: sampledAt,
        baseline: this.baseline,
        current: current,
        difference: difference
      };
    }
    this.hits++;
    if (this.hits < this.consecutive) {
      return null;
    }
    this.triggered = true;
    return {
      sampledAt: this.first.sampledAt,
      detectedAt: sampledAt,
      baseline: this.first.baseline,
      current: this.first.current,
      difference: this.first.difference
    };
  }
}
