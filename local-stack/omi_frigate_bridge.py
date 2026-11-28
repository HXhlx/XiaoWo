"""Frigate → Omi 桥接接口(占位,未接线)。

Frigate 子模块(third_party/frigate)留在 cochlearimplant_flutter 项目,指向 fork
HXhlx/frigate(dev @ 3bca9b8),保持上游干净。本文件只定义「Frigate 事件 → Omi
消费端」的最小契约,不导入 Frigate 或 omi 的任何模块,也不被任何启动路径
(omi_harness.sh / 后端 / 桌面端)引用。

日后真正启用时的接线方式(现在不做):
  1. 在 observer 侧车里跑 Frigate 的事件管线(review + review_descriptions);
  2. 事件结束后调用 make_sink().emit(ReviewEvent.from_frigate(row));
  3. 在 make_sink() 里按 env 选择真实 sink(如 POST omi /v3/memories,或写入
     桌面端 Rewind 时间线),替换默认的 NullSink。
这样 Frigate 本体零改动,融合与否只取决于是否实现并注入 sink。
"""

from __future__ import annotations

from dataclasses import dataclass
from enum import Enum
from typing import Protocol, runtime_checkable


class Severity(str, Enum):
    """镜像 frigate.review.types.SeverityEnum。"""

    alert = "alert"
    detection = "detection"


@dataclass(frozen=True)
class ReviewEvent:
    """镜像 frigate.models.ReviewSegment 的最小子集。

    只保留 Omi 消费端需要的字段;Frigate 的 thumb_path/data 原样透传,
    不在这里做语义解释(理解交给事件触发后的 VLM 层)。
    """

    id: str
    camera: str
    start_time: float
    end_time: float | None
    severity: Severity
    objects: tuple[str, ...] = ()
    description: str | None = None
    thumb_path: str | None = None

    @classmethod
    def from_frigate(cls, row: dict) -> "ReviewEvent":
        """从 ReviewSegment 的 model_to_dict 结果构造。

        row 形如 {id, camera, start_time, end_time, severity, thumb_path, data},
        data 为 JSON(含 objects/labels 等)。缺失字段按空值兜底。
        """
        data = row.get("data") or {}
        objects = data.get("objects") or data.get("labels") or []
        end = row.get("end_time")
        return cls(
            id=str(row["id"]),
            camera=str(row.get("camera", "")),
            start_time=float(row["start_time"]),
            end_time=float(end) if end is not None else None,
            severity=Severity(row.get("severity", "detection")),
            objects=tuple(str(o) for o in objects),
            description=data.get("description"),
            thumb_path=row.get("thumb_path"),
        )


@runtime_checkable
class OmiEventSink(Protocol):
    """Omi 侧消费端契约:接收一个已结束的 Frigate 事件。"""

    def emit(self, event: ReviewEvent) -> None: ...


class NullSink:
    """默认空实现:丢弃事件。占位阶段不接任何下游。"""

    def emit(self, event: ReviewEvent) -> None:  # noqa: ARG002 - 占位空实现
        return None


def make_sink() -> OmiEventSink:
    """sink 工厂:当前恒返回 NullSink。

    接线时在此按 env 选择真实 sink,调用方无需改动。
    """
    return NullSink()
