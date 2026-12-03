"""Display outputs: a Waveshare 2.13" panel (V2, V3 or V4), PNG files (dev/simulate), or nothing.

The Waveshare drivers (`waveshare_epd.epd2in13_V2` / `_V3` / `_V4`) come from
Waveshare's e-Paper repo; install.sh clones it and puts
RaspberryPi_JetsonNano/python/lib on the venv's path with a .pth file. They
are imported lazily so everything else runs without them.

Which panel: `epd_model` in scanner.json, "V2" | "V3" | "V4" | "auto". "auto"
reads the model picked in `warwalker-selftest` (saved to
/etc/warwalker/epd-model) and defaults to V4. All three are 250x122 (native
122x250 portrait, like our pages) and have the same calls except:

- V2: `init(update)` takes FULL_UPDATE (0) or PART_UPDATE (1). Partial
  refreshes need `init(PART_UPDATE)` once after the full refresh that set the
  base image (`displayPartBaseImage`), then `displayPartial` per frame.
- V3 / V4: `init()` takes no argument; `displayPartial` loads the partial
  LUT itself, so no extra init is needed between full and partial.

Refresh policy (RefreshPolicy): partial refresh at most every 5 s when the
image changed, a full refresh every 3 min (clears ghosting), and a full
refresh on start and before sleeping.
"""

import asyncio
import logging
import os
import threading
import time
from typing import Optional

from PIL import Image, ImageChops

log = logging.getLogger(__name__)


class RefreshPolicy:
    def __init__(self, partial_every: float = 5.0, full_every: float = 180.0) -> None:
        self.partial_every = partial_every
        self.full_every = full_every
        self.last_full: Optional[float] = None
        self.last_any: Optional[float] = None

    def decide(self, now: float, changed: bool, urgent: bool = False) -> Optional[str]:
        """'full', 'partial' or None (nothing to do)."""
        if self.last_full is None or now - self.last_full >= self.full_every:
            return "full"
        if not changed:
            return None
        if urgent or self.last_any is None or now - self.last_any >= self.partial_every - 1e-6:
            return "partial"
        return None

    def done(self, kind: str, now: float) -> None:
        self.last_any = now
        if kind == "full":
            self.last_full = now


class Display:
    """Base: holds the last image and applies the refresh policy."""

    def __init__(self, partial_every: float = 5.0, full_every: float = 180.0) -> None:
        self.policy = RefreshPolicy(partial_every, full_every)
        self.last: Optional[Image.Image] = None
        self.refreshes = {"full": 0, "partial": 0}
        # One panel push at a time, whichever thread asks (the display loop pushes
        # in an executor; the final summary at shutdown pushes from the loop thread).
        self._push_lock = threading.Lock()
        self.busy = False

    def _decide(self, image: Image.Image, urgent: bool, now: Optional[float]):
        now = time.monotonic() if now is None else now
        changed = self.last is None or ImageChops.difference(image.convert("1"), self.last.convert("1")).getbbox() is not None
        return self.policy.decide(now, changed, urgent), now

    def _locked_push(self, image: Image.Image, kind: str) -> None:
        with self._push_lock:
            self.busy = True
            try:
                self._push(image, kind)
            finally:
                self.busy = False

    def _record(self, image: Image.Image, kind: str, now: float) -> None:
        self.last = image.copy()
        self.policy.done(kind, now)
        self.refreshes[kind] += 1

    def show(self, image: Image.Image, urgent: bool = False, now: Optional[float] = None) -> Optional[str]:
        """Blocking push (splash, tests)."""
        kind, now = self._decide(image, urgent, now)
        if kind is None:
            return None
        self._locked_push(image, kind)
        self._record(image, kind, now)
        return kind

    async def show_async(self, image: Image.Image, urgent: bool = False) -> Optional[str]:
        """Same as show(), but the panel push (the Waveshare driver busy-waits
        on the BUSY pin for up to ~2 s on a full refresh) runs in a worker
        thread so scans, GPS and the phone link keep running meanwhile."""
        kind, now = self._decide(image, urgent, None)
        if kind is None:
            return None
        await asyncio.get_running_loop().run_in_executor(None, self._locked_push, image, kind)
        self._record(image, kind, now)
        return kind

    def _push(self, image: Image.Image, kind: str) -> None:
        raise NotImplementedError

    def final(self, image: Image.Image) -> None:
        """Full refresh, then power the panel down. The image stays with no power.
        Waits for a push still running in the executor (never two at once)."""
        with self._push_lock:
            self._push(image, "full")
            self.last = image.copy()
            self.sleep()

    def sleep(self) -> None:
        pass


class NullDisplay(Display):
    def _push(self, image, kind):
        pass


class PngDisplay(Display):
    """Writes latest.png plus <page>.png so a dev machine can watch the pages."""

    def __init__(self, out_dir: str, **kw) -> None:
        super().__init__(**kw)
        self.out_dir = out_dir
        self.page = "page"
        os.makedirs(out_dir, exist_ok=True)

    def final(self, image: Image.Image) -> None:
        self.page = "shutdown"
        super().final(image)

    def _push(self, image, kind):
        image.save(os.path.join(self.out_dir, "latest.png"))
        image.save(os.path.join(self.out_dir, "%s.png" % self.page))


EPD_MODELS = {"V2": "epd2in13_V2", "V3": "epd2in13_V3", "V4": "epd2in13_V4"}
DEFAULT_EPD_MODEL = "V4"
DEFAULT_EPD_MODEL_FILE = "/etc/warwalker/epd-model"


def normalize_model(value: Optional[str]) -> Optional[str]:
    """'v3', 'V3', '3', 'epd2in13_V3' -> 'V3'; anything else -> None."""
    if value is None:
        return None
    v = str(value).strip().upper().replace("EPD2IN13_", "")
    if v in ("2", "3", "4"):
        v = "V" + v
    return v if v in EPD_MODELS else None


def load_saved_model(path: str = DEFAULT_EPD_MODEL_FILE) -> Optional[str]:
    try:
        with open(path) as f:
            return normalize_model(f.read())
    except OSError:
        return None


def save_model(model: str, path: str = DEFAULT_EPD_MODEL_FILE) -> str:
    m = normalize_model(model)
    if m is None:
        raise ValueError("unknown e-ink model %r (V2, V3 or V4)" % model)
    d = os.path.dirname(path)
    if d:
        os.makedirs(d, exist_ok=True)
    tmp = path + ".tmp"
    with open(tmp, "w") as f:
        f.write(m + "\n")
    os.replace(tmp, path)
    return m


def resolve_epd_model(setting: Optional[str], path: str = DEFAULT_EPD_MODEL_FILE) -> str:
    """Config value -> 'V2' | 'V3' | 'V4'. 'auto' = the selftest's saved pick, else V4."""
    explicit = normalize_model(setting)
    if explicit is not None:
        return explicit
    if setting not in (None, "", "auto"):
        log.warning("unknown epd_model %r, using auto", setting)
    return load_saved_model(path) or DEFAULT_EPD_MODEL


def import_driver(model: str):
    import importlib
    return importlib.import_module("waveshare_epd." + EPD_MODELS[model])


class EpdPanel:
    """Hides the V2 / V3 / V4 driver differences (see the module docstring)."""

    def __init__(self, model: str, module=None) -> None:
        self.model = normalize_model(model) or DEFAULT_EPD_MODEL
        self.mod = module if module is not None else import_driver(self.model)
        self.epd = self.mod.EPD()
        self.width, self.height = self.epd.width, self.epd.height
        self._partial_ready = False

    def init_full(self) -> None:
        if self.model == "V2":
            self.epd.init(getattr(self.epd, "FULL_UPDATE", 0))
        else:
            self.epd.init()
        self._partial_ready = False

    def _init_partial(self) -> None:
        if self.model == "V2" and not self._partial_ready:
            self.epd.init(getattr(self.epd, "PART_UPDATE", 1))
        self._partial_ready = True

    def full(self, image: Image.Image) -> None:
        """Full refresh that also sets the base image later partial refreshes diff against."""
        self.init_full()
        self.epd.displayPartBaseImage(self.epd.getbuffer(image.convert("1")))

    def partial(self, image: Image.Image) -> None:
        self._init_partial()
        self.epd.displayPartial(self.epd.getbuffer(image.convert("1")))

    def plain(self, image: Image.Image) -> None:
        """One plain full refresh (selftest pattern)."""
        self.init_full()
        self.epd.display(self.epd.getbuffer(image.convert("1")))

    def sleep(self) -> None:
        self.epd.sleep()
        self._partial_ready = False


class EpdDisplay(Display):
    """Waveshare 2.13" V2 / V3 / V4 (122x250 native portrait, so our images need no rotation)."""

    def __init__(self, model: str = DEFAULT_EPD_MODEL, module=None, **kw) -> None:
        super().__init__(**kw)
        self.panel = EpdPanel(model, module)
        self.model = self.panel.model
        self.panel.init_full()
        self._awake = True
        log.info("e-ink: Waveshare 2.13in %s", self.model)

    def _wake(self) -> bool:
        """Re-init after sleep. True if it did (the next push must be a full one)."""
        if self._awake:
            return False
        self.panel.init_full()
        self._awake = True
        return True

    def _push(self, image, kind):
        woke = self._wake()
        if kind == "full" or woke:
            self.panel.full(image)
        else:
            self.panel.partial(image)

    def sleep(self) -> None:
        try:
            self.panel.sleep()
        finally:
            self._awake = False


def make_display(kind: str, png_dir: str = "", partial_every: float = 5.0, full_every: float = 180.0,
                 epd_model: str = DEFAULT_EPD_MODEL) -> Display:
    kw = {"partial_every": partial_every, "full_every": full_every}
    if kind == "png":
        return PngDisplay(png_dir or "out", **kw)
    if kind == "epd":
        try:
            return EpdDisplay(epd_model, **kw)
        except Exception as e:  # no SPI / no driver / no panel
            log.error("e-ink unavailable (%s); running headless", e)
    return NullDisplay(**kw)


# ------------------------------------------------------------------ selftest helper

def test_pattern(model: str, width: int = 122, height: int = 250) -> Image.Image:
    """A labelled page for the selftest's model picker: big model number, border,
    checkerboard and a diagonal, so a wrong driver is obvious (garbage, offset,
    mirrored or blank)."""
    from PIL import ImageDraw
    from .pages import font
    img = Image.new("1", (width, height), 255)
    d = ImageDraw.Draw(img)
    d.rectangle([0, 0, width - 1, height - 1], outline=0)
    d.rectangle([2, 2, width - 3, height - 3], outline=0)
    for y in range(8, 56, 8):
        for x in range(8, width - 8, 8):
            if (x + y) // 8 % 2 == 0:
                d.rectangle([x, y, x + 7, y + 7], fill=0)
    d.text((width // 2, 64), "DRIVER", font=font("px8"), fill=0, anchor="mt")
    d.text((width // 2, 140), model, font=font("cond", 64), fill=0, anchor="ms")
    d.text((width // 2, 152), "looks right?", font=font("px"), fill=0, anchor="mt")
    d.text((width // 2, 168), "answer " + model[-1], font=font("px8"), fill=0, anchor="mt")
    d.line([4, height - 24, width - 5, 186], fill=0, width=2)
    d.text((width // 2, height - 16), "WarWalker", font=font("px"), fill=0, anchor="mt")
    return img


def main(argv=None) -> int:
    """`python -m warwalker_scanner.display --test V3` draws the picker page with that driver;
    `--save V3 [--file PATH]` stores the pick; `--show` prints what `auto` resolves to."""
    import argparse
    ap = argparse.ArgumentParser(prog="warwalker_scanner.display")
    ap.add_argument("--test", metavar="MODEL", help="draw the labelled test page with this driver")
    ap.add_argument("--save", metavar="MODEL", help="remember this model for epd_model=auto")
    ap.add_argument("--show", action="store_true", help="print the model epd_model=auto uses")
    ap.add_argument("--png", metavar="PATH", help="with --test: write a PNG instead of driving the panel")
    ap.add_argument("--file", default=DEFAULT_EPD_MODEL_FILE)
    a = ap.parse_args(argv)
    if a.test:
        m = normalize_model(a.test)
        if m is None:
            ap.error("model must be V2, V3 or V4")
        img = test_pattern(m)
        if a.png:
            img.save(a.png)
        else:
            from waveshare_epd import epdconfig
            impl = type(epdconfig.implementation).__name__
            if impl != "RaspberryPi":
                print("driver picked GPIO backend %s, not RaspberryPi" % impl)
                return 2
            p = EpdPanel(m)
            p.plain(img)
            p.sleep()
    if a.save:
        print("saved", save_model(a.save, a.file))
    if a.show:
        print(resolve_epd_model("auto", a.file))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
