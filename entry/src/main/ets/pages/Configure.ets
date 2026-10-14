import { ExpandableText } from '../components/ExpandableText';
import { common } from '@kit.AbilityKit';
import { calculate, displayNumber, validateTemplate } from '../model/Analysis';
import { emptyTemplate, FieldValue, Formula, LabField, makeId, Template } from '../model/Lab';
import { labStore } from '../services/LabStore';

@Entry
@Component
struct Configure {
  @State name: string = '';
  @State fields: LabField[] = [];
  @State formulas: Formula[] = [];
  @State fieldName: string = '';
  @State fieldUnit: string = '';
  @State fieldKind: string = 'number';
  @State fieldRequired: boolean = true;
  @State formulaName: string = '';
  @State formulaUnit: string = '';
  @State expression: string = '';
  @State editFields: boolean = false;
  @State editFormulas: boolean = false;
  @State showMathKeys: boolean = false;
  @State trial: FieldValue[] = [];
  @State message: string = '';
  @State busy: boolean = true;
  @State ready: boolean = false;
  private leaving: boolean = false;

  aboutToAppear(): void {
    this.load();
  }

  private schema(): Template {
    return {
      name: this.name.trim(),
      fields: this.fields,
      formulas: this.formulas
    };
  }

  private async load(): Promise<void> {
    try {
      await labStore.init(this.getUIContext()
        .getHostContext() as common.UIAbilityContext);
      const template = await labStore.template();
      this.name = template.name;
      this.fields = template.fields;
      this.formulas = template.formulas;
      this.trial = this.fields.filter((field) => field.kind === 'number')
        .map((field): FieldValue => ({
          fieldId: field.id,
          value: '1'
        }));
      this.ready = true;
    } catch (error) {
      this.message = `配置读取失败：${(error as Error).message}`;
    }
    finally {
      this.busy = false;
    }
  }

  private addField(): void {
    const name = this.fieldName.trim();
    if (!name) {
      this.message = '请填写字段名称';
      return;
    }
    if (this.fields.some((field) => field.name === name)) {
      this.message = '字段名称不能重复';
      return;
    }
    const field: LabField = {
      id: makeId('f'),
      name: name,
      unit: this.fieldUnit.trim(),
      kind: this.fieldKind,
      required: this.fieldRequired
    };
    this.fields = [...this.fields, field];
    if (field.kind === 'number')
      this.trial = [...this.trial, {
        fieldId: field.id,
        value: '1'
      }];
    this.fieldName = '';
    this.fieldUnit = '';
    this.message = '';
  }

  private addFormula(): void {
    const formula: Formula = {
      id: makeId('c'),
      name: this.formulaName.trim(),
      unit: this.formulaUnit.trim(),
      expression: this.expression.trim()
    };
    const next: Template = {
      name: this.name.trim(),
      fields: this.fields,
      formulas: [...this.formulas, formula]
    };
    const error = validateTemplate(next);
    if (error) {
      this.message = error;
      return;
    }
    this.formulas = next.formulas;
    this.formulaName = '';
    this.formulaUnit = '';
    this.expression = '';
    this.message = '';
  }

  private removeField(field: LabField): void {
    if (this.formulas.some((formula) => formula.expression.includes(`{${field.id}}`))) {
      this.message = '请先删除或修改引用此字段的公式';
      return;
    }
    this.fields = this.fields.filter((item) => item.id !== field.id);
    this.trial = this.trial.filter((item) => item.fieldId !== field.id);
  }

  private async save(): Promise<void> {
    if (this.busy || !this.ready)
      return;
    this.busy = true;
    try {
      await labStore.saveTemplate(this.schema());
      this.leaving = true;
      this.getUIContext()
        .getRouter()
        .back();
    }
    catch (error) {
      this.message = (error as Error).message;
    }
    finally {
      this.busy = false;
    }
  }

  onBackPress(): boolean {
    if (this.leaving)
      return false;
    this.getUIContext()
      .showAlertDialog({
        title: '离开实验配置？',
        message: '未保存的修改将丢失。',
        primaryButton: {
          value: '继续编辑',
          action: () => { }
        },
        secondaryButton: {
          value: '离开',
          action: () => {
            this.leaving = true;
            this.getUIContext()
              .getRouter()
              .back();
          }
        }
      });
    return true;
  }

  private currentExpression(id: string): string {
    return this.formulas.find((formula) => formula.id === id)?.expression || '';
  }

  private trialResult(expression: string): string {
    const result = calculate(expression, this.trial, this.schema());
    return result.error || displayNumber(result.value);
  }

  @Builder
  sectionTitle(text: string) {
    Text(text)
      .fontSize(19)
      .fontWeight(FontWeight.Medium)
      .width('100%')
      .fontColor('#25282D')
  }

  build() {
    Column({
      space: 12
    }) {
      Row() {
        Button('返回')
          .type(ButtonType.Normal)
          .borderRadius(8)
          .height(42)
          .fontSize(15)
          .onClick(() => this.onBackPress())
          .backgroundColor('#ECEEF1')
          .fontColor('#353A42')
        Text('实验配置')
          .fontSize(22)
          .fontWeight(FontWeight.Medium)
          .layoutWeight(1)
          .margin({
            left: 16
          })
        Button('保存')
          .type(ButtonType.Normal)
          .borderRadius(8)
          .height(42)
          .fontSize(15)
          .onClick(() => this.save())
          .enabled(this.ready && !this.busy)
          .backgroundColor('#2F63A6')
      }.width('100%')
      Scroll() {
        Column({
          space: 16
        }) {
          Text('模板修改只用于新建批次，已有实验保留原字段和公式。')
            .fontSize(13)
            .fontColor('#717780')
            .width('100%')
          if (this.message)
            Text(this.message)
              .fontSize(14)
              .fontColor('#B45309')
              .width('100%')
          Column({
            space: 12
          }) {
            this.sectionTitle('实验名称')
            TextInput({
              text: this.name,
              placeholder: '填写实际实验名称'
            })
              .borderRadius(8)
              .backgroundColor('#F2F3F5')
              .fontSize(16)
              .onChange((text) => this.name = text)
          }.padding(16)
            .backgroundColor(Color.White)
            .borderRadius(8)
            .width('100%')
          Column({
            space: 12
          }) {
            Row() {
              Text('记录字段')
                .fontSize(20)
                .fontWeight(FontWeight.Medium)
                .layoutWeight(1)
              Button(this.editFields ? '完成编辑' : '编辑字段')
                .type(ButtonType.Normal)
                .fontSize(13)
                .height(36)
                .backgroundColor(Color.Transparent)
                .fontColor('#2F63A6')
                .onClick(() => this.editFields = !this.editFields)
            }.width('100%')
            ExpandableText({
              text: '字段填原始数据，例如：第一段时间 10 min、第二段时间 20 min。字段名写含义，单位写 min，类型选数值。',
              textSize: 13,
              color: '#717780'
            })
              .width('100%')
            ForEach(this.fields, (field: LabField) => {
              Column({
                space: 8
              }) {
                Row() {
                  Text(`${field.name}${field.unit ? ` (${field.unit})` : ''} · ${field.kind === 'number' ? '数值' : field.kind === 'category' ? '类别' : '文本'} · ${field.required ? '必填' : '选填'}`)
                    .maxLines(1)
                    .textOverflow({
                      overflow: TextOverflow.Ellipsis
                    })
                    .fontSize(12)
                    .fontColor('#717780')
                    .layoutWeight(1)
                  Button('移除')
                    .type(ButtonType.Normal)
                    .borderRadius(8)
                    .height(42)
                    .fontSize(15)
                    .fontSize(12)
                    .backgroundColor('#FFF1F2')
                    .fontColor('#BE123C')
                    .onClick(() => this.removeField(field))
                }.width('100%')
                if (this.editFields) {
                  TextInput({
                    text: field.name,
                    placeholder: '字段名称'
                  })
                    .borderRadius(8)
                    .backgroundColor('#F2F3F5')
                    .fontSize(16)
                    .onChange((text) => {
                      this.fields = this.fields.map((item) => item.id === field.id ? {
                        id: item.id,
                        name: text,
                        unit: item.unit,
                        kind: item.kind,
                        required: item.required
                      } : item);
                    })
                  TextInput({
                    text: field.unit,
                    placeholder: '单位，可留空'
                  })
                    .borderRadius(8)
                    .backgroundColor('#F2F3F5')
                    .fontSize(16)
                    .onChange((text) => {
                      this.fields = this.fields.map((item) => item.id === field.id ? {
                        id: item.id,
                        name: item.name,
                        unit: text,
                        kind: item.kind,
                        required: item.required
                      } : item);
                    })
                }
              }.padding(12)
                .backgroundColor('#F5F6F8')
                .borderRadius(8)
                .width('100%')
            }, (field: LabField) => field.id)
            TextInput({
              text: this.fieldName,
              placeholder: '新增字段名称'
            })
              .borderRadius(8)
              .backgroundColor('#F2F3F5')
              .fontSize(16)
              .onChange((text) => this.fieldName = text)
            TextInput({
              text: this.fieldUnit,
              placeholder: '单位，如实际实验使用的单位'
            })
              .borderRadius(8)
              .backgroundColor('#F2F3F5')
              .fontSize(16)
              .onChange((text) => this.fieldUnit = text)
            Row({
              space: 12
            }) {
              Select([{
                value: '数值'
              }, {
                value: '文本'
              }, {
                value: '类别'
              }])
                .borderRadius(8)
                .backgroundColor('#F2F3F5')
                .font({
                  size: 15
                })
                .height(42)
                .selected(['number', 'text', 'category'].indexOf(this.fieldKind))
                .value(this.fieldKind === 'number' ? '数值' : this.fieldKind === 'text' ? '文本' : '类别')
                .onSelect((index) => this.fieldKind = ['number', 'text', 'category'][index])
              Checkbox()
                .select(this.fieldRequired)
                .onChange((value) => this.fieldRequired = value)
              Text('必填')
                .fontSize(14)
            }.width('100%')
            Button('添加字段')
              .type(ButtonType.Normal)
              .borderRadius(8)
              .height(42)
              .fontSize(15)
              .width('100%')
              .backgroundColor('#ECEEF1')
              .fontColor('#2F63A6')
              .enabled(this.ready)
              .onClick(() => this.addField())
          }.padding(16)
            .backgroundColor(Color.White)
            .borderRadius(8)
            .width('100%')
          Column({
            space: 12
          }) {
            Row() {
              Text('计算公式')
                .fontSize(20)
                .fontWeight(FontWeight.Medium)
                .layoutWeight(1)
              Button(this.editFormulas ? '完成编辑' : '编辑公式')
                .type(ButtonType.Normal)
                .fontSize(13)
                .height(36)
                .backgroundColor(Color.Transparent)
                .fontColor('#2F63A6')
                .onClick(() => this.editFormulas = !this.editFormulas)
            }.width('100%')
            ExpandableText({
              summary: '公式填写与运算说明',
              text: '公式是计算结果。例如：名称填“求和”，单位填 min，依次点“第一段时间”、输入 +、点“第二段时间”。系统会插入带花括号的字段引用，试算填 10 和 20，应得到 30。支持下方列出的运算和函数，不引用其他公式。' + '\n\n' + '运算：+  -  *  /  ^（乘方） %（取余）及英文括号。先乘方，再乘除和取余，最后加减；-2^2 = -4，2^3^2 = 512。' + '\n\n' + '函数：sqrt(9) 开根号；abs(-3) 绝对值；ln(e) 自然对数；log10(100) 常用对数；exp(1) 指数；min(2,3) 最小值；max(2,3) 最大值；round(3.14159,2) 保留小数；floor(2.8) 向下取整；ceil(2.1) 向上取整。常量 pi、e；科学计数法如 1e-3。' + '\n\n' + '% 是取余，例如 10%3 = 1。百分比请用 A/B*100，单位填 %。round 小数位数为 0—12；按实际浮点值舍入，正负恰好一半时远离零。函数参数用英文逗号分隔。',
              textSize: 13,
              color: '#717780'
            })
              .width('100%')
            ForEach(this.formulas, (formula: Formula) => {
              Column({
                space: 8
              }) {
                Row() {
                  Text(`${formula.name} ${formula.unit}`)
                    .maxLines(1)
                    .textOverflow({
                      overflow: TextOverflow.Ellipsis
                    })
                    .fontWeight(FontWeight.Medium)
                    .layoutWeight(1)
                  Button('移除')
                    .type(ButtonType.Normal)
                    .borderRadius(8)
                    .height(42)
                    .fontSize(15)
                    .fontSize(12)
                    .backgroundColor('#FFF1F2')
                    .fontColor('#BE123C')
                    .onClick(() => this.formulas = this.formulas.filter((item) => item.id !== formula.id))
                }
                if (this.editFormulas) {
                  TextInput({
                    text: this.currentExpression(formula.id)
                  })
                    .borderRadius(8)
                    .backgroundColor('#F2F3F5')
                    .fontSize(16)
                    .onChange((text) => {
                      this.formulas = this.formulas.map((item) => item.id === formula.id ? {
                        id: item.id,
                        name: item.name,
                        expression: text,
                        unit: item.unit
                      } : item);
                    })
                  Text(`试算：${this.trialResult(this.currentExpression(formula.id))}`)
                    .fontSize(13)
                    .fontColor('#2F63A6')
                    .width('100%')
                }
              }.padding(12)
                .backgroundColor('#F5F6F8')
                .borderRadius(8)
                .width('100%')
            }, (formula: Formula) => formula.id)
            TextInput({
              text: this.formulaName,
              placeholder: '新增公式名称'
            })
              .borderRadius(8)
              .backgroundColor('#F2F3F5')
              .fontSize(16)
              .onChange((text) => this.formulaName = text)
            TextInput({
              text: this.formulaUnit,
              placeholder: '结果单位，可留空'
            })
              .borderRadius(8)
              .backgroundColor('#F2F3F5')
              .fontSize(16)
              .onChange((text) => this.formulaUnit = text)
            TextArea({
              text: this.expression,
              placeholder: '点击下方字段插入，再填写运算符'
            })
              .borderRadius(8)
              .backgroundColor('#F2F3F5')
              .fontSize(16)
              .height(90)
              .onChange((text) => this.expression = text)
            Flex({
              wrap: FlexWrap.Wrap
            }) {
              ForEach(this.fields.filter((field) => field.kind === 'number'), (field: LabField) => {
                Button(field.name)
                  .type(ButtonType.Normal)
                  .borderRadius(8)
                  .height(42)
                  .fontSize(15)
                  .fontSize(12)
                  .margin(4)
                  .backgroundColor('#ECEEF1')
                  .fontColor('#2F63A6')
                  .onClick(() => this.expression += `{${field.id}}`)
              }, (field: LabField) => field.id)
            }.width('100%')
            Button(this.showMathKeys ? '运算符与函数 · 收起' : '运算符与函数 · 展开')
              .type(ButtonType.Normal)
              .borderRadius(8)
              .fontSize(14)
              .height(40)
              .width('100%')
              .backgroundColor('#ECEEF1')
              .fontColor('#2F63A6')
              .onClick(() => this.showMathKeys = !this.showMathKeys)
            if (this.showMathKeys) {
              Flex({
                wrap: FlexWrap.Wrap
              }) {
                ForEach(['+', '-', '*', '/', '^', '%', '(', ')', ',', 'sqrt(', 'abs(', 'ln(', 'log10(', 'exp(', 'min(', 'max(', 'round(', 'floor(', 'ceil(', 'pi', 'e'], (symbol: string) => {
                  Button(symbol)
                    .type(ButtonType.Normal)
                    .borderRadius(8)
                    .fontSize(14)
                    .height(36)
                    .margin(4)
                    .backgroundColor('#ECEEF1')
                    .fontColor('#2F63A6')
                    .onClick(() => this.expression += symbol)
                }, (symbol: string) => symbol)
              }
            .
              width('100%')
            }
            if (this.expression)
              Text(`当前试算：${this.trialResult(this.expression)}`)
                .fontSize(13)
                .fontColor('#717780')
                .width('100%')
            Button('添加公式')
              .type(ButtonType.Normal)
              .borderRadius(8)
              .height(42)
              .fontSize(15)
              .width('100%')
              .backgroundColor('#ECEEF1')
              .fontColor('#2F63A6')
              .enabled(this.ready)
              .onClick(() => this.addFormula())
            Text('试算输入（仅验证公式，不保存为实验记录）')
              .fontSize(13)
              .fontColor('#717780')
              .width('100%')
            ForEach(this.fields.filter((field) => field.kind === 'number'), (field: LabField) => {
              Row({
                space: 8
              }) {
                Text(field.name)
                  .fontSize(13)
                  .width('40%')
                TextInput({
                  text: this.trial.find((item) => item.fieldId === field.id)?.value || '',
                  placeholder: '试算值'
                })
                  .borderRadius(8)
                  .backgroundColor('#F2F3F5')
                  .fontSize(16)
                  .layoutWeight(1)
                  .onChange((text) => {
                    this.trial = this.trial.map((item) => item.fieldId === field.id ? {
                      fieldId: item.fieldId,
                      value: text
                    } : item);
                  })
              }.width('100%')
            }, (field: LabField) => field.id)
          }.padding(16)
            .backgroundColor(Color.White)
            .borderRadius(8)
            .width('100%')
        }.width('100%')
          .padding({
            bottom: 24
          })
      }.layoutWeight(1)
        .width('100%')
        .scrollBar(BarState.Off)
    }.padding(20)
      .width('100%')
      .height('100%')
      .backgroundColor('#F5F6F8')
  }
}
