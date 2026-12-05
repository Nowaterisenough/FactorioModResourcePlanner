# 矿区装货站样例

以下布局均在 Factorio 中实建。前三组使用传送带装车，自动并带的负载阈值为 0.8～1.0。前三张组合图左侧为全景，右上为矿机出口，右下为装货站。

打开对应的蓝图文本，在 GitHub 点击 **Raw** 并复制全文，然后在游戏蓝图库中选择「导入字符串」。蓝图包含采矿设备和站内铁路。放置后接入电网和铁路网，并按示例编组放置列车。

## 阶梯形铁矿 · 紧凑小矿机

1 台车头、2 节货厢，单侧装货。矿区通过 6 条采集带出矿。截图时各节货厢的矿石数量依次为 2,000、2,000。

![阶梯形铁矿 · 紧凑小矿机与装货站实测截图](01-iron-short.jpg)

[导入蓝图](01-iron-short-blueprint.txt) · [矿区全景](screenshots/01-iron-short-sample-full.png) · [矿边出口](screenshots/01-iron-short-sample-mouth.png) · [装货站](screenshots/01-iron-short-sample-train.png)

## L 形铜矿 · 稀疏大矿机

1 台车头、3 节货厢，双侧装货。矿区通过 2 条采集带出矿。截图时各节货厢的矿石数量依次为 1,525、1,514、1,462。

![L 形铜矿 · 稀疏大矿机与装货站实测截图](02-copper-elbow.jpg)

[导入蓝图](02-copper-elbow-blueprint.txt) · [矿区全景](screenshots/02-copper-elbow-sample-full.png) · [矿边出口](screenshots/02-copper-elbow-sample-mouth.png) · [装货站](screenshots/02-copper-elbow-sample-train.png)

## 哑铃形铁矿 · 超紧凑大矿机

2 台车头、4 节货厢，双侧装货。矿区通过 16 条采集带出矿。截图时各节货厢的矿石数量依次为 2,000、2,000、2,000、2,000。

![哑铃形铁矿 · 超紧凑大矿机与装货站实测截图](03-iron-peanut.jpg)

[导入蓝图](03-iron-peanut-blueprint.txt) · [矿区全景](screenshots/03-iron-peanut-sample-full.png) · [矿边出口](screenshots/03-iron-peanut-sample-mouth.png) · [装货站](screenshots/03-iron-peanut-sample-train.png)

## 雷神星废料 · 左右纵轨，五线双侧直装

站场右侧是一条向北的进站主轨，左侧是一条向南的出站主轨。5 条横向装车线在两端各以一个 90° 弯直接接入纵轨。导入后，把来车线路接在右下端，去卸车站的线路接在左下端，接通电网。五个装车站同名「雷神星废料直装 1-4」，每站限停一列。

这块废料矿上，站台直轨端点到纵轨中心各为 13 格。股道中心距 12 格，每列车由 1 台机车牵引 4 节货厢。40 台大矿机从两侧直装，18 根避雷针覆盖站场。

蓝图已在 Factorio 2.1.25《太空时代》中重新导入。五列自动列车通过同一入口，分别进入五条股道并同时停站，20 节货厢均从两侧收到废料。五列车随后由左侧纵轨驶达下游车站。

![五条横向装车线各自转弯接入两侧纵轨，右下进、左下出](screenshots/04-fulgora-direct-train.png)

[导入五线纵轨蓝图](04-fulgora-direct-train-blueprint.txt) · [游戏原图](screenshots/04-fulgora-direct-train.png)

### 编组实测截图

在 43×53 格废料矿上，18 种编组完成五线装车。`1-9`、`4-16` 和 `8-16-8` 使用沿股道方向加长至 141×53 格的矿区。表中第三个数字为反向尾部机车数。

| 前置机车 | 点击编组查看装车原图 |
| --- | --- |
| 1 | [1-1](consist-ratios/1-1.jpg) · [1-2](consist-ratios/1-2.jpg) · [1-3](consist-ratios/1-3.jpg) · [1-4](consist-ratios/1-4.jpg) · [1-4-1](consist-ratios/1-4-1.jpg) · [1-7](consist-ratios/1-7.jpg) · [1-8](consist-ratios/1-8.jpg) · [1-9](consist-ratios/1-9.jpg) |
| 2 | [2-1](consist-ratios/2-1.jpg) · [2-2](consist-ratios/2-2.jpg) · [2-4](consist-ratios/2-4.jpg) · [2-4-1](consist-ratios/2-4-1.jpg) · [2-6](consist-ratios/2-6.jpg) · [2-8](consist-ratios/2-8.jpg) · [2-8-2](consist-ratios/2-8-2.jpg) |
| 4 | [4-1](consist-ratios/4-1.jpg) · [4-2](consist-ratios/4-2.jpg) · [4-4](consist-ratios/4-4.jpg) · [4-8](consist-ratios/4-8.jpg) · [4-16](consist-ratios/4-16.jpg) |
| 8 | [8-16-8](consist-ratios/8-16-8.jpg) |

[逐组实测数据](consist-ratios/consist-results.json)
