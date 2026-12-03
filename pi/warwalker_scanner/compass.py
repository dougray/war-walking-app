"""Magnetometer heading (QMC5883L / HMC5883L on I2C, as on the BN-880) with
hard-iron calibration, plus the heading fallback to GPS course.

The BN-880 sits flat at the top of the case (antenna to the sky), so the
compass is level while the scanner hangs upright; tilt is not compensated.
`mount_offset` (config) rotates the sensor's X axis onto "the way the screen faces".
"""

import json
import logging
import math
import os
import time
from dataclasses import dataclass
from typing import List, Optional, Tuple

log = logging.getLogger(__name__)

QMC5883L_ADDR = 0x0D
HMC5883L_ADDR = 0x1E

Vec = Tuple[float, float, float]


class Magnetometer:
    name = "none"

    def read(self) -> Optional[Vec]:
        raise NotImplementedError


def _s16(lo: int, hi: int) -> int:
    v = (hi << 8) | lo
    return v - 65536 if v & 0x8000 else v


class QMC5883L(Magnetometer):
    name = "QMC5883L"

    def __init__(self, bus, addr: int = QMC5883L_ADDR) -> None:
        self.bus, self.addr = bus, addr
        bus.write_byte_data(addr, 0x0B, 0x01)   # SET/RESET period
        bus.write_byte_data(addr, 0x09, 0x1D)   # OSR 512, RNG 8 G, ODR 200 Hz, continuous

    def read(self) -> Optional[Vec]:
        status = self.bus.read_byte_data(self.addr, 0x06)
        if not status & 0x01:
            return None
        d = self.bus.read_i2c_block_data(self.addr, 0x00, 6)
        return (float(_s16(d[0], d[1])), float(_s16(d[2], d[3])), float(_s16(d[4], d[5])))


class HMC5883L(Magnetometer):
    name = "HMC5883L"

    def __init__(self, bus, addr: int = HMC5883L_ADDR) -> None:
        self.bus, self.addr = bus, addr
        bus.write_byte_data(addr, 0x00, 0x70)   # 8 samples averaged, 15 Hz
        bus.write_byte_data(addr, 0x01, 0x20)   # gain 1090 LSB/G
        bus.write_byte_data(addr, 0x02, 0x00)   # continuous

    def read(self) -> Optional[Vec]:
        d = self.bus.read_i2c_block_data(self.addr, 0x03, 6)  # X, Z, Y, big-endian
        x, z, y = _s16(d[1], d[0]), _s16(d[3], d[2]), _s16(d[5], d[4])
        if -4096 in (x, y, z):  # overflow marker
            return None
        return (float(x), float(y), float(z))


def detect(bus_num: int = 1) -> Optional[Magnetometer]:
    """Probe the I2C bus for a QMC5883L (0x0D) or HMC5883L (0x1E). None if absent."""
    try:
        from smbus2 import SMBus  # lazy: not needed on a dev machine
    except ImportError:
        log.info("smbus2 not installed, no compass")
        return None
    try:
        bus = SMBus(bus_num)
    except OSError as e:
        log.info("no I2C bus %d: %s", bus_num, e)
        return None
    for cls, addr in ((QMC5883L, QMC5883L_ADDR), (HMC5883L, HMC5883L_ADDR)):
        try:
            bus.read_byte_data(addr, 0x00)
            dev = cls(bus, addr)
            log.info("compass: %s at 0x%02x", cls.name, addr)
            return dev
        except OSError:
            continue
    return None


@dataclass
class Calibration:
    """Hard-iron offsets plus a per-axis scale (cheap soft-iron) from min/max."""
    off_x: float = 0.0
    off_y: float = 0.0
    scale_x: float = 1.0
    scale_y: float = 1.0
    valid: bool = False

    @classmethod
    def from_samples(cls, samples: List[Vec]) -> "Calibration":
        if len(samples) < 20:
            raise ValueError("need at least 20 samples")
        xs = [s[0] for s in samples]
        ys = [s[1] for s in samples]
        rx, ry = (max(xs) - min(xs)) / 2.0, (max(ys) - min(ys)) / 2.0
        if rx < 1e-6 or ry < 1e-6:
            raise ValueError("no rotation seen; turn the scanner through a full figure-8")
        avg = (rx + ry) / 2.0
        return cls((max(xs) + min(xs)) / 2.0, (max(ys) + min(ys)) / 2.0, avg / rx, avg / ry, True)

    def apply(self, v: Vec) -> Tuple[float, float]:
        return ((v[0] - self.off_x) * self.scale_x, (v[1] - self.off_y) * self.scale_y)

    def save(self, path: str) -> None:
        os.makedirs(os.path.dirname(path) or ".", exist_ok=True)
        tmp = path + ".tmp"
        with open(tmp, "w") as f:
            json.dump(self.__dict__, f)
        os.replace(tmp, path)

    @classmethod
    def load(cls, path: str) -> "Calibration":
        try:
            with open(path) as f:
                d = json.load(f)
            return cls(**{k: d[k] for k in ("off_x", "off_y", "scale_x", "scale_y", "valid") if k in d})
        except (OSError, ValueError, TypeError):
            return cls()


def raw_heading(x: float, y: float, declination: float = 0.0, mount_offset: float = 0.0) -> float:
    """Heading in degrees true from calibrated X/Y (X forward, Y right/east when facing north)."""
    h = math.degrees(math.atan2(y, x))
    return (h + declination + mount_offset) % 360.0


class Compass:
    """Reads the magnetometer, smooths heading, runs the figure-8 calibration."""

    def __init__(self, mag: Optional[Magnetometer], cal_path: str, declination: float = 2.5,
                 mount_offset: float = 0.0, smoothing: float = 0.3) -> None:
        self.mag = mag
        self.cal_path = cal_path
        self.cal = Calibration.load(cal_path)
        self.declination = declination
        self.mount_offset = mount_offset
        self.smoothing = smoothing
        self.heading: Optional[float] = None
        self._samples: Optional[List[Vec]] = None
        self.calibrating_until = 0.0

    @property
    def present(self) -> bool:
        return self.mag is not None

    def start_calibration(self, seconds: float = 20.0) -> None:
        self._samples = []
        self.calibrating_until = time.monotonic() + seconds

    @property
    def calibrating(self) -> bool:
        return self._samples is not None

    def poll(self) -> Optional[float]:
        if self.mag is None:
            return None
        try:
            v = self.mag.read()
        except OSError as e:
            log.debug("compass read: %s", e)
            return self.heading
        if v is None:
            return self.heading
        if self._samples is not None:
            self._samples.append(v)
            if time.monotonic() >= self.calibrating_until:
                self.finish_calibration()
        x, y = self.cal.apply(v)
        h = raw_heading(x, y, self.declination, self.mount_offset)
        if self.heading is None:
            self.heading = h
        else:  # exponential smoothing on the circle
            d = (h - self.heading + 180.0) % 360.0 - 180.0
            self.heading = (self.heading + self.smoothing * d) % 360.0
        return self.heading

    def finish_calibration(self) -> bool:
        samples, self._samples = self._samples or [], None
        try:
            self.cal = Calibration.from_samples(samples)
        except ValueError as e:
            log.warning("compass calibration failed: %s", e)
            return False
        self.cal.save(self.cal_path)
        self.heading = None
        return True


def resolve_heading(compass_heading: Optional[float], compass_calibrated: bool,
                    gps_course: Optional[float], gps_speed: Optional[float],
                    last: Optional[float], moving_speed: float = 1.0) -> Tuple[Optional[float], str]:
    """Pick the heading to show. Returns (heading, source) with source in
    {"compass", "gps", "last", "none"}.

    * A calibrated compass wins (it works standing still).
    * Otherwise, when moving (speed >= moving_speed m/s, about a slow walk), the GPS course.
    * An uncalibrated compass is used only when GPS course is not usable.
    * Otherwise the last heading we had, else none.
    """
    if compass_heading is not None and compass_calibrated:
        return compass_heading % 360.0, "compass"
    moving = gps_speed is not None and gps_speed >= moving_speed and gps_course is not None
    if moving:
        return gps_course % 360.0, "gps"
    if compass_heading is not None:
        return compass_heading % 360.0, "compass"
    if last is not None:
        return last % 360.0, "last"
    return None, "none"
