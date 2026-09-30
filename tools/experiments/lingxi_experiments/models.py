"""实验边界的数据对象；不包含拼音算法。"""
from dataclasses import dataclass, field
from pathlib import Path


@dataclass(frozen=True)
class Dataset:
    id: str
    path: Path
    sha256: str
    readings: Path | None
    readings_sha256: str | None
    role: str
    input_kind: str
    applicable_schemes: tuple[str, ...]
    subsets: tuple[dict, ...]
    parent: str | None = None
    partition: str | None = None
    partition_recipe: dict | None = None
    source_data_rows: tuple[int, ...] = ()
    generation_record: Path | None = None
    generation_record_sha256: str | None = None
    exclude_acceptance_overlap: bool = False


@dataclass(frozen=True)
class Manifest:
    path: Path
    datasets: dict[str, Dataset]


@dataclass(frozen=True)
class ValidatedInputs:
    manifest: Manifest
    config_path: Path
    config: dict
    dictionary: Path
    datasets: tuple[Dataset, ...]
    hashes: dict[Path, str]
    learner: Path | None = None


@dataclass(frozen=True)
class Partition:
    development: list[dict]
    acceptance: list[dict]


@dataclass(frozen=True)
class RunConfig:
    dataset: str
    scheme: str
    learning_mode: str = "cold"
    engine_tunes: dict = field(default_factory=dict)
    learner_config: dict = field(default_factory=dict)
    seed: int = 20260930
    variant: str = "typed"
