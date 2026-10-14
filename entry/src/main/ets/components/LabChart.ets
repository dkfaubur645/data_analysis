import { CategoryCount, ChartPoint } from '../model/Lab';
import { displayNumber, localTime } from '../model/Analysis';

@Component
export struct LabChart {
  @Prop @Watch('redraw') points: ChartPoint[] = [];
  @Prop @Watch('redraw') groups: CategoryCount[] = [];
  @Prop @Watch('redraw') chartType: string = 'line';
  @Prop title: string = '';
  @State selected: string = '点击图表查看数据';
  private context: CanvasRenderingContext2D = new CanvasRenderingContext2D(new RenderingContextSettings(true));
  private canvasWidth: number = 300;
  private canvasHeight: number = 260;
  private colors: string[] = ['#2F63A6', '#438C88', '#BB8239', '#8270A6', '#B65B63', '#717780'];
  private slices: CategoryCount[] = [];
  private xPositions: number[] = [];

  private redraw(): void {
    const c = this.context;
    c.clearRect(0, 0, this.canvasWidth, this.canvasHeight);
    c.font = '16vp sans-serif';
    c.textBaseline = 'middle';
    this.selected = '点击图表查看数据';
    this.xPositions = [];
    if (this.chartType === 'pie')
      this.drawPie(); else
      this.drawLine();
  }

  private empty(text: string): void {
    this.context.fillStyle = '#717780';
    this.context.textAlign = 'center';
    this.context.fillText(text, this.canvasWidth / 2, this.canvasHeight / 2);
  }

  private drawLine(): void {
    const valid = this.points.filter((item) => item.value !== null);
    if (!valid.length) {
      this.empty('暂无有效数值');
      return;
    }
    const c = this.context;
    const left = Math.max(64, Math.min(this.canvasWidth * 0.38, 84));
    const right = this.canvasWidth - 18;
    const top = 20;
    const bottom = this.canvasHeight - 70;
    let min = Math.min(...valid.map((item) => item.value as number));
    let max = Math.max(...valid.map((item) => item.value as number));
    const padding = max === min ? Math.max(Math.abs(max) * 0.1, 1) : (max - min) * 0.08;
    min -= padding;
    max += padding;
    for (let i = 0; i <= 4; i++) {
      const y = bottom - (bottom - top) * i / 4;
      c.strokeStyle = '#ECEEF1';
      c.beginPath();
      c.moveTo(left, y);
      c.lineTo(right, y);
      c.stroke();
      c.fillStyle = '#555D68';
      c.textAlign = 'right';
      c.fillText(this.axisLabel(min + (max - min) * i / 4), left - 10, y, left - 14);
    }
    c.strokeStyle = '#94A3B8';
    c.beginPath();
    c.moveTo(left, top);
    c.lineTo(left, bottom);
    c.lineTo(right, bottom);
    c.stroke();
    const first = this.points[0].time;
    const last = this.points[this.points.length - 1].time;
    c.strokeStyle = '#2F63A6';
    c.lineWidth = 2;
    c.beginPath();
    let connecting = false;
    this.points.forEach((point) => {
      const x = last === first ? (left + right) / 2 : left + (right - left) * (point.time - first) / (last - first);
      this.xPositions.push(x);
      if (point.value === null) {
        connecting = false;
        return;
      }
      const y = bottom - (bottom - top) * (point.value - min) / (max - min);
      if (connecting)
        c.lineTo(x, y); else
        c.moveTo(x, y);
      connecting = true;
    });
    c.stroke();
    this.points.forEach((point, index) => {
      if (point.value === null)
        return;
      const y = bottom - (bottom - top) * (point.value - min) / (max - min);
      c.fillStyle = '#2F63A6';
      c.beginPath();
      c.arc(this.xPositions[index], y, 3, 0, Math.PI * 2);
      c.fill();
    });
    c.font = '14vp sans-serif';
    c.fillStyle = '#555D68';
    if (first === last) {
      c.textAlign = 'center';
      c.fillText(localTime(first)
        .slice(5, 10), (left + right) / 2, bottom + 24);
      c.fillText(localTime(first)
        .slice(11, 16), (left + right) / 2, bottom + 45);
    } else {
      c.textAlign = 'left';
      c.fillText(localTime(first)
        .slice(5, 10), left, bottom + 24);
      c.fillText(localTime(first)
        .slice(11, 16), left, bottom + 45);
      c.textAlign = 'right';
      c.fillText(localTime(last)
        .slice(5, 10), right, bottom + 24);
      c.fillText(localTime(last)
        .slice(11, 16), right, bottom + 45);
    }
    c.lineWidth = 1;
  }

  private axisLabel(value: number): string {
    const absolute = Math.abs(value);
    return absolute >= 100000 || (absolute > 0 && absolute < 0.001)
      ? value.toExponential(2) : `${Number(value.toPrecision(4))}`;
  }

  private legendGroups(): CategoryCount[] {
    const result = this.groups.slice(0, 5);
    if (this.groups.length > 5)
      result.push({
        name: '其他',
        count: this.groups.slice(5)
          .reduce((sum, item) => sum + item.count, 0)
      });
    return result;
  }

  private percentage(group: CategoryCount): string {
    const total = this.groups.reduce((sum, item) => sum + item.count, 0);
    return total ? `${(group.count / total * 100).toFixed(1)}%` : '0%';
  }

  private drawPie(): void {
    this.slices = this.legendGroups();
    const total = this.slices.reduce((sum, item) => sum + item.count, 0);
    if (!total) {
      this.empty('暂无类别数据');
      return;
    }
    const c = this.context;
    const radius = Math.min(this.canvasWidth / 2 - 16, 88);
    let angle = -Math.PI / 2;
    this.slices.forEach((group, index) => {
      const end = angle + Math.PI * 2 * group.count / total;
      c.fillStyle = this.colors[index];
      c.beginPath();
      c.moveTo(this.canvasWidth / 2, 100);
      c.arc(this.canvasWidth / 2, 100, radius, angle, end);
      c.closePath();
      c.fill();
      angle = end;
    });
  }

  private select(x: number, y: number): void {
    if (this.chartType === 'pie') {
      const radius = Math.min(this.canvasWidth / 2 - 16, 88);
      if (Math.hypot(x - this.canvasWidth / 2, y - 100) > radius)
        return;
      let angle = Math.atan2(y - 100, x - this.canvasWidth / 2) + Math.PI / 2;
      if (angle < 0)
        angle += Math.PI * 2;
      const total = this.slices.reduce((sum, item) => sum + item.count, 0);
      let end = 0;
      for (const group of this.slices) {
        end += Math.PI * 2 * group.count / total;
        if (angle <= end) {
          this.selected = `${group.name}：${group.count}条，占${(group.count / total * 100).toFixed(1)}%`;
          break;
        }
      }
    } else
      if (this.xPositions.length) {
        let index = 0;
        this.xPositions.forEach((position, candidate) => {
          if (Math.abs(position - x) < Math.abs(this.xPositions[index] - x))
            index = candidate;
        });
        const point = this.points[index];
        this.selected = `${localTime(point.time)} · ${point.label}：${displayNumber(point.value)}`;
      }
  }

  build() {
    Column({
      space: 10
    }) {
      Text(this.title)
        .fontSize(18)
        .fontWeight(FontWeight.Medium)
        .width('100%')
      Canvas(this.context)
        .width('100%')
        .height(this.chartType === 'pie' ? 200 : 300)
        .onReady(() => this.redraw())
        .onAreaChange((oldArea, area) => {
          this.canvasWidth = Number(area.width);
          this.canvasHeight = Number(area.height);
          this.redraw();
        })
        .onTouch((event: TouchEvent) => {
          if (event.type === TouchType.Down && event.touches.length)
            this.select(event.touches[0].x, event.touches[0].y);
        })
      if (this.chartType === 'pie') {
        Column({
          space: 12
        }) {
          ForEach(this.legendGroups(), (group: CategoryCount, index: number) => {
            Row({
              space: 10
            }) {
              Rect()
                .width(14)
                .height(14)
                .fill(this.colors[index])
              Text(group.name)
                .fontSize(16)
                .fontColor('#353A42')
                .layoutWeight(1)
              Text(`${group.count}条 · ${this.percentage(group)}`)
                .fontSize(15)
                .fontColor('#555D68')
            }.width('100%')
          }, (group: CategoryCount, index: number) => `${index}_${group.name}_${group.count}`)
        }.width('100%')
      }
      Text(this.selected)
        .fontSize(14)
        .fontColor('#717780')
        .width('100%')
    }.padding(16)
      .backgroundColor(Color.White)
      .borderRadius(8)
      .width('100%')
  }
}
