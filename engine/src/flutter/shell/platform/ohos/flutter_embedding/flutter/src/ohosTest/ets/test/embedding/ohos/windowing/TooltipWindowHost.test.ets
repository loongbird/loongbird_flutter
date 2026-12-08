/*
 * Copyright (c) 2026 Huawei Device Co., Ltd. All rights reserved.
 * Use of this source code is governed by a BSD-style license that can be
 * found in the LICENSE_HW file.
 */

import { describe, expect, it, Level } from '@ohos/hypium';
import window from '@ohos.window';
import { TooltipWindowHost, BirthPlacement } from
  '../../../../../../main/ets/embedding/ohos/windowing/TooltipWindowHost';
import { WindowPositionResult } from
  '../../../../../../main/ets/embedding/engine/FlutterNapi';
import { WindowArchetype } from
  '../../../../../../main/ets/embedding/ohos/windowing/WindowingUtils';
import { WindowHostContext } from
  '../../../../../../main/ets/embedding/ohos/windowing/WindowHostContext';
import { FakeWindow, FakeHostContext, FakeRect, FakeFlutterView, FakeEngineForHost, sleep, tooltipRequest } from './Fakes';
import { FlutterView } from '../../../../../../main/ets/view/FlutterView';
import Any from '../../../../../../main/ets/plugin/common/Any';

/** Concrete subclass exposing the protected hooks. */
class TestTooltipHost extends TooltipWindowHost {
  constructor(ctx: WindowHostContext, viewId: number, parentViewId: number) {
    super(ctx, viewId, tooltipRequest(parentViewId));
  }

  // ---- computePlacementRect seams ----

  testDpr: number = 2.0;

  /** 0 鈫?returns placePhysical (PHYSICAL px); else "no positioner". */
  placementRc: number = 1;
  placePhysical: window.Rect = { left: 160, top: 240, width: 250, height: 100 };

  /** Positioner args per call (child W/H, parent L/T/W/H, work L/T/W/H 鈥?
   * all PHYSICAL). */
  placementArgs: Array<number> = new Array<number>();
  placementCalls: number = 0;
  workAreaPhysicalRect: window.Rect = { left: 0, top: 0, width: 1000, height: 800 };

  protected computePlacement(pos: WindowPositionResult,
                             childSize: window.Size,
                             parentRect: window.Rect,
                             workArea: window.Rect): boolean {
    this.placementArgs = [childSize.width, childSize.height,
      parentRect.left, parentRect.top, parentRect.width, parentRect.height,
      workArea.left, workArea.top, workArea.width, workArea.height];
    this.placementCalls += 1;
    if (this.placementRc === 0) {
      pos.set(this.placePhysical.left, this.placePhysical.top,
        this.placePhysical.width, this.placePhysical.height);
      return true;
    }
    return false;
  }

  protected async getWorkArea(): Promise<window.Rect> {
    return this.workAreaPhysicalRect;
  }

  protected densityPixels(_parentWnd: window.Window | undefined): number {
    return this.testDpr;
  }

  async placementRectForTest(parentWnd: window.Window,
                             logical: window.Size): Promise<BirthPlacement> {
    return this.computePlacementRect(parentWnd, logical);
  }
}

// Parent-move tracking / policy close is deliberately NOT host-side; the
// window's lifetime policy belongs to the framework.

/** Decorated parent: frame (100,200 1000x800) + (10,20) inset 鈫?content
 * rect (110,220 980x760) in physical px. */
function decoratedParent(): FakeWindow {
  const fake = new FakeWindow();
  fake.props.windowRect = new FakeRect(100, 200, 1000, 800) as ESObject as window.Rect;
  fake.props.drawableRect = new FakeRect(10, 20, 980, 760) as ESObject as window.Rect;
  return fake;
}

/** Host with `own` as its OS window and a view-0 parent host. */
function mountedHost(ctx: FakeHostContext, own: FakeWindow,
                     parent: FakeWindow, viewId: number): TestTooltipHost {
  const parentHost = new TestTooltipHost(ctx, 0, 0);
  parentHost.setWindow(parent as ESObject as window.Window);
  ctx.hosts.set('0', parentHost);
  const host = new TestTooltipHost(ctx, viewId, 0);
  host.setWindow(own as ESObject as window.Window);
  return host;
}

export default function tooltipWindowHostTest() {
  describe('TooltipWindowHost.constructor', () => {
    it('passes the TOOLTIP archetype', Level.LEVEL0, () => {
      const ctx = new FakeHostContext();
      const host: TestTooltipHost = new TestTooltipHost(ctx, 1, 0);
      expect(host.archetype).assertEqual(WindowArchetype.TOOLTIP);
    });
  });

  describe('TooltipWindowHost.computePlacementRect', () => {
    it('anchors at the positioner result verbatim (physical domain)',
      Level.LEVEL0, async (done: Function) => {
        const ctx = new FakeHostContext();
        const parent = decoratedParent();
        const host = new TestTooltipHost(ctx, 5, 0);
        host.placementRc = 0;
        const birth = await host.placementRectForTest(
          parent as ESObject as window.Window, { width: 400, height: 200 });
        expect(birth.placed).assertTrue();
        expect(birth.rect.left).assertEqual(160);
        expect(birth.rect.top).assertEqual(240);
        expect(birth.rect.width).assertEqual(250);
        expect(birth.rect.height).assertEqual(100);
        done();
      });

    it('feeds the positioner funnel-physical size + parent content rect + work area, all physical',
      Level.LEVEL0, async (done: Function) => {
        const ctx = new FakeHostContext();
        const parent = decoratedParent();
        const host = new TestTooltipHost(ctx, 6, 0);
        host.placementRc = 0;
        await host.placementRectForTest(
          parent as ESObject as window.Window, { width: 400, height: 200 });
        const a = host.placementArgs;
        expect(a.length).assertEqual(10);
        expect(a[0]).assertEqual(800);   // funnel 400x200 脳 dpr 2
        expect(a[1]).assertEqual(400);
        expect(a[2]).assertEqual(110);   // content rect, physical
        expect(a[3]).assertEqual(220);
        expect(a[4]).assertEqual(980);
        expect(a[5]).assertEqual(760);
        expect(a[6]).assertEqual(0);     // work area, physical
        expect(a[7]).assertEqual(0);
        expect(a[8]).assertEqual(1000);
        expect(a[9]).assertEqual(800);
        done();
      });

    it('keeps default system placement when there is no positioner (rc !== 0)',
      Level.LEVEL0, async (done: Function) => {
        const ctx = new FakeHostContext();
        const parent = decoratedParent();
        const host = new TestTooltipHost(ctx, 7, 0);
        host.placementRc = 1;
        const birth = await host.placementRectForTest(
          parent as ESObject as window.Window, { width: 400, height: 200 });
        expect(birth.placed).assertFalse();
        expect(birth.rect.left).assertEqual(0);
        expect(birth.rect.top).assertEqual(0);
        expect(birth.rect.width).assertEqual(800);  // funnel 脳 dpr
        expect(birth.rect.height).assertEqual(400);
        expect(host.placementArgs[0]).assertEqual(800);
        expect(host.placementArgs[1]).assertEqual(400);
        done();
      });

    it('applies a positioner shrink to the birth size (win32 rect verbatim)',
      Level.LEVEL0, async (done: Function) => {
        const ctx = new FakeHostContext();
        const parent = decoratedParent();
        const host = new TestTooltipHost(ctx, 8, 0);
        host.placementRc = 0;
        host.placePhysical = { left: 160, top: 240, width: 120, height: 80 };
        const birth = await host.placementRectForTest(
          parent as ESObject as window.Window, { width: 400, height: 200 });
        expect(birth.placed).assertTrue();
        expect(birth.rect.width).assertEqual(120);
        expect(birth.rect.height).assertEqual(80);
        done();
      });

    it('floors the size at 1px when the positioner returns degenerate dims',
      Level.LEVEL0, async (done: Function) => {
        const ctx = new FakeHostContext();
        const parent = decoratedParent();
        const host = new TestTooltipHost(ctx, 9, 0);
        host.placementRc = 0;
        host.placePhysical = { left: 160, top: 240, width: 0, height: 0 };
        const birth = await host.placementRectForTest(
          parent as ESObject as window.Window, { width: 400, height: 200 });
        expect(birth.placed).assertTrue();
        expect(birth.rect.left).assertEqual(160);
        expect(birth.rect.top).assertEqual(240);
        expect(birth.rect.width).assertEqual(1);  // floored at 1px, no funnel
        expect(birth.rect.height).assertEqual(1);
        done();
      });
  });

  describe('TooltipWindowHost.didUpdateViewSize', () => {
    it('feeds the stored content size (physical, verbatim) to the positioner, not the funnel size',
      Level.LEVEL0, async (done: Function) => {
        const ctx = new FakeHostContext();
        const own = new FakeWindow();
        const parent = new FakeWindow();
        const host = mountedHost(ctx, own, parent, 11);
        host.placementRc = 0;

        // No content report yet 鈫?early-out (birth stays offscreen).
        await host.updatePosition();
        expect(host.placementCalls).assertEqual(0);

        host.didUpdateViewSize(600, 300);
        await sleep(0);
        expect(host.placementCalls).assertEqual(1);
        expect(host.placementArgs[0]).assertEqual(600);
        expect(host.placementArgs[1]).assertEqual(300);
        done();
      });

    it('dedups unchanged content sizes (win32 DidUpdateViewSize early-out)',
      Level.LEVEL0, async (done: Function) => {
        const ctx = new FakeHostContext();
        const own = new FakeWindow();
        const parent = new FakeWindow();
        const host = mountedHost(ctx, own, parent, 12);
        host.placementRc = 0;

        host.didUpdateViewSize(600, 300);
        host.didUpdateViewSize(600, 300);  // unchanged 鈫?no re-placement
        await sleep(0);
        expect(host.placementCalls).assertEqual(1);
        done();
      });

    it('coalesces reports arriving while a placement is in flight (latest wins)',
      Level.LEVEL0, async (done: Function) => {
        const ctx = new FakeHostContext();
        const own = new FakeWindow();
        const parent = new FakeWindow();
        const host = mountedHost(ctx, own, parent, 13);
        host.placementRc = 0;

        // Three reports while the first placement is in flight 鈫?two runs,
        // the re-run seeing the LATEST size (physical).
        host.didUpdateViewSize(600, 300);
        host.didUpdateViewSize(700, 350);
        host.didUpdateViewSize(800, 400);
        await sleep(0);
        await sleep(0);
        expect(host.placementCalls).assertEqual(2);
        expect(host.placementArgs[0]).assertEqual(800);
        expect(host.placementArgs[1]).assertEqual(400);
        done();
      });

    it('moves and resizes the sub-window to the positioner rect (physical)',
      Level.LEVEL0, async (done: Function) => {
        const ctx = new FakeHostContext();
        const own = new FakeWindow();
        const parent = new FakeWindow();
        const host = mountedHost(ctx, own, parent, 14);
        host.placementRc = 0;
        host.didUpdateViewSize(600, 300);
        await sleep(0);
        await sleep(0);
        expect(own.moveCalls.length).assertEqual(1);
        expect(own.moveCalls[0][0]).assertEqual(160);
        expect(own.moveCalls[0][1]).assertEqual(240);
        expect(own.resizeCalls.length).assertEqual(1);
        expect(own.resizeCalls[0][0]).assertEqual(250);
        expect(own.resizeCalls[0][1]).assertEqual(100);
        done();
      });
  });

  describe('TooltipWindowHost.viewAttachEngine', () => {
    it('fails when the parent host has no view', Level.LEVEL0, () => {
      const ctx = new FakeHostContext();
      const host = new TestTooltipHost(ctx, 21, 0);
      const ok: boolean = (host as Any).viewAttachEngine();
      expect(ok).assertEqual(false);
      // failAttach reports an OS-close for this view and drops bookkeeping.
      expect(ctx.osClosedViewIds.length).assertEqual(1);
      expect(ctx.osClosedViewIds[0]).assertEqual(21);
    });

    it('fails when the parent view has no engine', Level.LEVEL0, () => {
      const ctx = new FakeHostContext();
      const parentHost = new TestTooltipHost(ctx, 0, 0);
      const parentFv = new FakeFlutterView();
      parentFv.engine = null;
      parentHost.setFlutterView(parentFv as ESObject as FlutterView);
      ctx.hosts.set('0', parentHost);
      const ownFv = new FakeFlutterView();
      ownFv.attached = false;
      ctx.flutterViews.set('22', ownFv as ESObject as FlutterView);
      const host = new TestTooltipHost(ctx, 22, 0);
      const ok: boolean = (host as Any).viewAttachEngine();
      expect(ok).assertEqual(false);
      expect(ownFv.attachCalls).assertEqual(0);
    });

    it('attaches to the parent engine and restores the text handler', Level.LEVEL0, () => {
      const ctx = new FakeHostContext();
      const parentHost = new TestTooltipHost(ctx, 0, 0);
      const parentFv = new FakeFlutterView();
      const engine = new FakeEngineForHost();
      engine.textChannel.textInputMethodHandler = 'keep-me';
      parentFv.engine = engine;
      parentHost.setFlutterView(parentFv as ESObject as FlutterView);
      ctx.hosts.set('0', parentHost);
      const ownFv = new FakeFlutterView();
      ownFv.attached = false;
      ctx.flutterViews.set('23', ownFv as ESObject as FlutterView);
      const host = new TestTooltipHost(ctx, 23, 0);
      const ok: boolean = (host as Any).viewAttachEngine();
      expect(ok).assertEqual(true);
      expect(ownFv.attachCalls).assertEqual(1);
      // The engine-wide text handler is preserved across the attach.
      expect(engine.textChannel.setCalls).assertEqual(1);
      expect(engine.textChannel.textInputMethodHandler).assertEqual('keep-me');
    });

    it('reuses an already-attached view without touching the engine', Level.LEVEL0, () => {
      const ctx = new FakeHostContext();
      const parentHost = new TestTooltipHost(ctx, 0, 0);
      const parentFv = new FakeFlutterView();
      parentFv.attached = true;
      parentHost.setFlutterView(parentFv as ESObject as FlutterView);
      ctx.hosts.set('0', parentHost);
      const ownFv = new FakeFlutterView();
      ownFv.attached = true;
      ctx.flutterViews.set('24', ownFv as ESObject as FlutterView);
      const host = new TestTooltipHost(ctx, 24, 0);
      const ok: boolean = (host as Any).viewAttachEngine();
      expect(ok).assertEqual(true);
      expect(ownFv.attachCalls).assertEqual(0);
    });
  });

  describe('TooltipWindowHost.birthSize', () => {
    it('uses the min constraints as the birth rect when set', Level.LEVEL0, () => {
      const ctx = new FakeHostContext();
      const host = new TestTooltipHost(ctx, 25, 0);
      const request: Any = (host as Any).request;
      request.preferredConstraints.hasViewConstraints = true;
      request.preferredConstraints.viewMinWidth = 320;
      request.preferredConstraints.viewMinHeight = 180;
      const size: window.Size = (host as Any).initialWindowRect();
      expect(size.width).assertEqual(320);
      expect(size.height).assertEqual(180);
    });

    it('falls back to the 400x200 default without constraints', Level.LEVEL0, () => {
      const ctx = new FakeHostContext();
      const host = new TestTooltipHost(ctx, 26, 0);
      const size: window.Size = (host as Any).initialWindowRect();
      expect(size.width).assertEqual(400);
      expect(size.height).assertEqual(200);
    });

    it('prefers max, then min, then the drawable fallback for the surface',
      Level.LEVEL0, () => {
        const ctx = new FakeHostContext();
        const host = new TestTooltipHost(ctx, 27, 0);
        const request: Any = (host as Any).request;
        request.preferredConstraints.hasViewConstraints = true;
        request.preferredConstraints.viewMaxWidth = 500;
        request.preferredConstraints.viewMaxHeight = 250;
        const parent = decoratedParent();
        let size: window.Size = (host as Any).initialSurfaceSize(parent as ESObject as window.Window);
        expect(size.width).assertEqual(500);
        expect(size.height).assertEqual(250);
        request.preferredConstraints.viewMaxWidth = 0;
        request.preferredConstraints.viewMaxHeight = 0;
        request.preferredConstraints.viewMinWidth = 300;
        request.preferredConstraints.viewMinHeight = 150;
        size = (host as Any).initialSurfaceSize(parent as ESObject as window.Window);
        expect(size.width).assertEqual(300);
        expect(size.height).assertEqual(150);
        request.preferredConstraints.viewMinWidth = 0;
        request.preferredConstraints.viewMinHeight = 0;
        size = (host as Any).initialSurfaceSize(parent as ESObject as window.Window);
        // drawable 980x760 physical / dpr 2 鈫?490x380 logical.
        expect(size.width).assertEqual(490);
        expect(size.height).assertEqual(380);
      });
  });

  describe('TooltipWindowHost.detachView', () => {
    it('restores the engine-wide text handler across teardown', Level.LEVEL0, () => {
      const ctx = new FakeHostContext();
      const host = new TestTooltipHost(ctx, 28, 0);
      const fv = new FakeFlutterView();
      fv.attached = true;
      const engine = new FakeEngineForHost();
      engine.textChannel.textInputMethodHandler = 'keep-on-detach';
      fv.engine = engine;
      host.setFlutterView(fv as ESObject as FlutterView);
      host.detachView();
      expect(fv.detachCalls).assertEqual(1);
      expect(engine.textChannel.setCalls).assertEqual(1);
      expect(engine.textChannel.textInputMethodHandler).assertEqual('keep-on-detach');
    });

    it('is a plain super detach without a view', Level.LEVEL0, () => {
      const ctx = new FakeHostContext();
      const host = new TestTooltipHost(ctx, 29, 0);
      host.detachView();
      expect(host.getFlutterView()).assertNull();
    });
  });

  describe('TooltipWindowHost.parentDismissal', () => {
    it('closes on parent INACTIVE and unregisters the listeners', Level.LEVEL0, () => {
      const ctx = new FakeHostContext();
      const own = new FakeWindow();
      const parent = new FakeWindow();
      const host = mountedHost(ctx, own, parent, 30);
      (host as Any).registerParentWndEvent(parent as ESObject as window.Window);
      expect(parent.windowEventCb).not().assertNull();
      expect(parent.sizeChangeCb).not().assertNull();
      parent.windowEventCb!(window.WindowEventType.WINDOW_INACTIVE);
      expect(ctx.osClosedViewIds.length).assertEqual(1);
      expect(ctx.osClosedViewIds[0]).assertEqual(30);
      // unregisterParentWndEvent dropped both listeners.
      expect(parent.windowEventCb).assertUndefined();
      expect(parent.sizeChangeCb).assertUndefined();
    });

    it('ignores drag size-same events and closes on a real resize',
      Level.LEVEL0, () => {
        const ctx = new FakeHostContext();
        const own = new FakeWindow();
        const parent = new FakeWindow();
        const host = mountedHost(ctx, own, parent, 31);
        (host as Any).registerParentWndEvent(parent as ESObject as window.Window);
        // Default fake rect is 1000x800: same-size report is filtered.
        parent.sizeChangeCb!({ width: 1000, height: 800 });
        expect(ctx.osClosedViewIds.length).assertEqual(0);
        parent.sizeChangeCb!({ width: 900, height: 700 });
        expect(ctx.osClosedViewIds.length).assertEqual(1);
        expect(ctx.osClosedViewIds[0]).assertEqual(31);
      });

    it('close is idempotent across repeated parent events', Level.LEVEL0, () => {
      const ctx = new FakeHostContext();
      const own = new FakeWindow();
      const parent = new FakeWindow();
      const host = mountedHost(ctx, own, parent, 32);
      (host as Any).registerParentWndEvent(parent as ESObject as window.Window);
      parent.windowEventCb!(window.WindowEventType.WINDOW_HIDDEN);
      // Second event after unregister: cb was dropped, nothing more happens.
      expect(ctx.osClosedViewIds.length).assertEqual(1);
      if (parent.windowEventCb !== undefined) {
        parent.windowEventCb!(window.WindowEventType.WINDOW_DESTROYED);
      }
      expect(ctx.osClosedViewIds.length).assertEqual(1);
    });
  });

  describe('TooltipWindowHost.closeHost', () => {
    it('is a no-op without a sub-window', Level.LEVEL0, () => {
      const ctx = new FakeHostContext();
      const host = new TestTooltipHost(ctx, 33, 0);
      (host as Any).closeHost();
      expect(host.getWindow()).assertNull();
    });

    it('destroys the sub-window best-effort', Level.LEVEL0, () => {
      const ctx = new FakeHostContext();
      const own = new FakeWindow();
      const host = new TestTooltipHost(ctx, 34, 0);
      host.setWindow(own as ESObject as window.Window);
      (host as Any).closeHost();
      expect(own.destroyCount).assertEqual(1);
    });

    it('tolerates destroyWindow throwing', Level.LEVEL0, () => {
      const ctx = new FakeHostContext();
      const own = new FakeWindow();
      own.destroyThrows = true;
      const host = new TestTooltipHost(ctx, 35, 0);
      host.setWindow(own as ESObject as window.Window);
      let threw = false;
      try {
        (host as Any).closeHost();
      } catch (e) {
        threw = true;
      }
      expect(threw).assertEqual(false);
      expect(own.destroyCount).assertEqual(1);
    });
  });

  describe('TooltipWindowHost.setWindowStyle', () => {
    it('applies the decoration-free style best-effort', Level.LEVEL0, async (done: Function) => {
      const ctx = new FakeHostContext();
      const host = new TestTooltipHost(ctx, 36, 0);
      const win = new FakeWindow();
      await (host as Any).setWindowStyle(win as ESObject as window.Window);
      expect(win.backgroundColor).assertEqual('#00000000');
      expect(win.shadowRadius).assertEqual(0);
      expect(win.cornerRadius).assertEqual(0);
      done();
    });
  });
}
