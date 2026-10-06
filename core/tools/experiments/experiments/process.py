"""记录参数数组、工作目录、退出码与原始输出。"""
import subprocess
from .json_io import write_json


def execute(argv, cwd, directory, executor=subprocess.run):
    directory.mkdir(parents=True, exist_ok=True)
    command = {"argv": [str(arg) for arg in argv], "cwd": str(cwd), "shell": False}
    write_json(directory/"command.json", command)
    try:
        result = executor(command["argv"], cwd=cwd, capture_output=True, text=True)
    except OSError as error:
        command.update(exit_code=None, error=str(error))
        write_json(directory/"command.json", command)
        raise
    (directory/"stdout.log").write_text(result.stdout or "", encoding="utf-8")
    (directory/"stderr.log").write_text(result.stderr or "", encoding="utf-8")
    command["exit_code"] = result.returncode
    write_json(directory/"command.json", command)
    if result.returncode:
        raise ValueError(f"command exited {result.returncode}; see {directory/'stderr.log'}")
    return result
