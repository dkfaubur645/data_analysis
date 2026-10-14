@Component
export struct ExpandableText {
  @Prop @Watch('reset') text: string = '';
  @Prop summary: string = '';
  @Prop textSize: number = 14;
  @Prop color: string = '#717780';
  @Prop weight: FontWeight = FontWeight.Normal;
  @State expanded: boolean = false;

  private reset(): void {
    this.expanded = false;
  }

  build() {
    Row({
      space: 8
    }) {
      Text(this.expanded ? this.text : this.summary || this.text.replace(/\s+/g, ' '))
        .fontSize(this.textSize)
        .fontColor(this.color)
        .fontWeight(this.weight)
        .maxLines(this.expanded ? undefined : 1)
        .textOverflow({
          overflow: TextOverflow.Ellipsis
        })
        .layoutWeight(1)
      Text(this.expanded ? '收起' : '展开')
        .fontSize(12)
        .fontColor('#717780')
    }
    .
    alignItems(VerticalAlign.Top)
      .width('100%')
      .padding({
        top: 4,
        bottom: 4
      })
      .onClick(() => this.expanded = !this.expanded)
      .accessibilityText(`${this.expanded ? '收起' : '展开'}：${this.text}`)
  }
}
