"""One-connection check of the Flow gimbal.

The gimbal stops being discoverable for a while after a connection ends, so this
does everything in a single session: status, vibrate, button events, a small
pan right then left, live angles, and recenter.
"""
import asyncio

from insta360_flow_pro2 import Flow


async def main() -> None:
    print("Connecting (up to 30 s)...", flush=True)
    async with Flow(scan_timeout=30.0) as flow:
        print(f"handshake acknowledged: {flow.handshake_acked}", flush=True)

        print("== status ==", flush=True)
        try:
            status = await flow.get_status()
            print(status.as_dict(), flush=True)
        except Exception as error:  # keep going so the other steps still run
            print(f"status failed: {error!r}", flush=True)

        print("== vibrate (the gimbal should buzz) ==", flush=True)
        await flow.vibrate()
        await asyncio.sleep(2)

        print("== events: press shutter, trigger, zoom wheel, joystick for 20 s ==", flush=True)
        flow.on_event = lambda e: print(f"  event cmd={e.cmd} frame={e.frame}  {e.control} {e.action}", flush=True)
        await flow.enable_events()
        await asyncio.sleep(20)
        flow.on_event = None

        print("== angles before moving ==", flush=True)
        try:
            print(await flow.get_angles(), flush=True)
        except Exception as error:
            print(f"angles failed: {error!r}", flush=True)

        print("== small pan right, then left (the gimbal should move) ==", flush=True)
        await flow.nudge(40, 0, duration=0.8)
        await asyncio.sleep(0.5)
        try:
            print("after pan right:", await flow.get_angles(), flush=True)
        except Exception as error:
            print(f"angles failed: {error!r}", flush=True)
        await flow.nudge(-40, 0, duration=0.8)
        await asyncio.sleep(0.5)

        print("== small tilt up, then down ==", flush=True)
        await flow.nudge(0, 40, duration=0.6)
        await asyncio.sleep(0.3)
        await flow.nudge(0, -40, duration=0.6)
        await asyncio.sleep(0.5)

        print("== recenter ==", flush=True)
        await flow.recenter()
        await asyncio.sleep(2)
        print("Done.", flush=True)


if __name__ == "__main__":
    try:
        asyncio.run(main())
    except Exception as error:
        print(f"FAILED: {error!r}")
