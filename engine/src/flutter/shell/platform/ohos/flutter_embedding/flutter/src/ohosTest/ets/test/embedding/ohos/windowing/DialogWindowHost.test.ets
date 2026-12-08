/*
 * Copyright (c) 2026 Huawei Device Co., Ltd. All rights reserved.
 * Use of this source code is governed by a BSD-style license that can be
 * found in the LICENSE_HW file.
 */

import { describe, expect, it, Level } from '@ohos/hypium';
import window from '@ohos.window';
import { DialogWindowHost } from
  '../../../../../../main/ets/embedding/ohos/windowing/DialogWindowHost';
import { WindowArchetype, WindowSizeRequest, WindowConstraints } from
  '../../../../../../main/ets/embedding/ohos/windowing/WindowingUtils';
import { WindowHostContext } from
  '../../../../../../main/ets/embedding/ohos/windowing/WindowHostContext';
import { FakeWindow, FakeHostContext, FakeFlutterView, FakeEngineForHost, dialogRequest } from './Fakes';
import { FlutterView } from '../../../../../../main/ets/view/FlutterView';
import Any from '../../../../../../main/ets/plugin/common/Any';

/** Concrete subclass exposing the protected hooks of DialogWindowHost. */
class TestDialogHost extends DialogWindowHost {
  constructor(ctx: WindowHostContext, viewId: number, parentViewId: number, w: number, h: number) {
    super(ctx, viewId, dialogRequest(parentViewId, w, h, ''));
  }

  protected densityPixels(_win: window.Window | undefined): number {
    return 1.0;
  }
}

function constraintsForDialog(minW: number, minH: number, maxW: number, maxH: number): WindowConstraints {
  const c = new WindowConstraints();
  c.hasViewConstraints = true;
  c.viewMinWidth = minW;
  c.viewMinHeight = minH;
  c.viewMaxWidth = maxW;
  c.viewMaxHeight = maxH;
  return c;
}

export default function dialogWindowHostTest() {
  describe('DialogWindowHost.constructor', () => {
    it('passes the DIALOG archetype', Level.LEVEL0, () => {
      const ctx = new FakeHostContext();
      const host: TestDialogHost = new TestDialogHost(ctx, 1, 0, 100, 80);
      expect(host.archetype).assertEqual(WindowArchetype.DIALOG);
    });
  });

  describe('DialogWindowHost.viewAttachEngine', () => {
    it('fails when the parent host has no view', Level.LEVEL0, () => {
      const ctx = new FakeHostContext();
      const host = new TestDialogHost(ctx, 2, 0, 100, 80);
      const ok: boolean = (host as Any).viewAttachEngine();
      expect(ok).assertEqual(false);
      expect(ctx.osClosedViewIds.length).assertEqual(1);
      expect(ctx.osClosedViewIds[0]).assertEqual(2);
    });

    it('fails when the parent view has no engine', Level.LEVEL0, () => {
      const ctx = new FakeHostContext();
      const parentHost = new TestDialogHost(ctx, 0, 0, 100, 80);
      const parentFv = new FakeFlutterView();
      parentFv.engine = null;
      parentHost.setFlutterView(parentFv as ESObject as FlutterView);
      ctx.hosts.set('0', parentHost);
      const ownFv = new FakeFlutterView();
      ownFv.attached = false;
      ctx.flutterViews.set('3', ownFv as ESObject as FlutterView);
      const host = new TestDialogHost(ctx, 3, 0, 100, 80);
      const ok: boolean = (host as Any).viewAttachEngine();
      expect(ok).assertEqual(false);
      expect(ownFv.attachCalls).assertEqual(0);
    });

    it('attaches to the parent engine and reuses an attached view', Level.LEVEL0, () => {
      const ctx = new FakeHostContext();
      const parentHost = new TestDialogHost(ctx, 0, 0, 100, 80);
      const parentFv = new FakeFlutterView();
      const engine = new FakeEngineForHost();
      parentFv.engine = engine;
      parentHost.setFlutterView(parentFv as ESObject as FlutterView);
      ctx.hosts.set('0', parentHost);
      const ownFv = new FakeFlutterView();
      ownFv.attached = false;
      ctx.flutterViews.set('4', ownFv as ESObject as FlutterView);
      const host = new TestDialogHost(ctx, 4, 0, 100, 80);
      const ok: boolean = (host as Any).viewAttachEngine();
      expect(ok).assertEqual(true);
      expect(ownFv.attachCalls).assertEqual(1);
      // A second run with the view now attached touches nothing.
      const ok2: boolean = (host as Any).viewAttachEngine();
      expect(ok2).assertEqual(true);
      expect(ownFv.attachCalls).assertEqual(1);
    });
  });

  describe('DialogWindowHost.getInitialRect', () => {
    it('centers a known preferred size over the owner window', Level.LEVEL0, () => {
      const ctx = new FakeHostContext();
      const host = new TestDialogHost(ctx, 5, 0, 400, 300);
      const preferred = new WindowSizeRequest();
      preferred.hasPreferredViewSize = true;
      preferred.preferredViewWidth = 400;
      preferred.preferredViewHeight = 300;
      const owner = new FakeWindow();
      // FakeWindow default frame 0,0 1000x800, dpr 1 鈫?400x300 centered.
      const rect = host.getInitialRect(preferred,
        constraintsForDialog(200, 100, 800, 600), owner as ESObject as window.Window);
      expect(rect.left).assertEqual(300);
      expect(rect.top).assertEqual(250);
      expect(rect.width).assertEqual(400);
      expect(rect.height).assertEqual(300);
    });

    it('sized-to-content uses the min constraints as the client size', Level.LEVEL0, () => {
      const ctx = new FakeHostContext();
      const host = new TestDialogHost(ctx, 6, 0, 400, 300);
      (host as Any).request.sizedToContent = true;
      const preferred = new WindowSizeRequest();
      const rect = host.getInitialRect(preferred,
        constraintsForDialog(200, 100, 800, 600), undefined);
      expect(rect.width).assertEqual(200);
      expect(rect.height).assertEqual(100);
      // Without an owner the origin stays "system decides".
      expect(rect.left).assertEqual(0);
      expect(rect.top).assertEqual(0);
    });

    it('returns a zero rect when the client size is empty', Level.LEVEL0, () => {
      const ctx = new FakeHostContext();
      const host = new TestDialogHost(ctx, 7, 0, 0, 0);
      const preferred = new WindowSizeRequest();
      const rect = host.getInitialRect(preferred, new WindowConstraints(), undefined);
      expect(rect.width).assertEqual(0);
      expect(rect.height).assertEqual(0);
    });
  });

  describe('DialogWindowHost.closeHost', () => {
    it('is a no-op without a sub-window', Level.LEVEL0, () => {
      const ctx = new FakeHostContext();
      const host = new TestDialogHost(ctx, 8, 0, 100, 80);
      (host as Any).closeHost();
      expect(host.getWindow()).assertNull();
    });

    it('destroys the sub-window and tolerates a throwing destroy', Level.LEVEL0, () => {
      const ctx = new FakeHostContext();
      const own = new FakeWindow();
      const host = new TestDialogHost(ctx, 9, 0, 100, 80);
      host.setWindow(own as ESObject as window.Window);
      (host as Any).closeHost();
      expect(own.destroyCount).assertEqual(1);
      const throwing = new FakeWindow();
      throwing.destroyThrows = true;
      const host2 = new TestDialogHost(ctx, 10, 0, 100, 80);
      host2.setWindow(throwing as ESObject as window.Window);
      let threw = false;
      try {
        (host2 as Any).closeHost();
      } catch (e) {
        threw = true;
      }
      expect(threw).assertEqual(false);
      expect(throwing.destroyCount).assertEqual(1);
    });
  });

  describe('DialogWindowHost.failAttach', () => {
    it('drops a created sub-window on late failures', Level.LEVEL0, () => {
      const ctx = new FakeHostContext();
      const own = new FakeWindow();
      const fv = new FakeFlutterView();
      fv.attached = true;
      const host = new TestDialogHost(ctx, 11, 0, 100, 80);
      host.setWindow(own as ESObject as window.Window);
      host.setFlutterView(fv as ESObject as FlutterView);
      (host as Any).failAttach('late-failure');
      expect(own.destroyCount).assertEqual(1);
      expect(fv.detachCalls).assertEqual(1);
      expect(ctx.osClosedViewIds.length).assertEqual(1);
      expect(ctx.osClosedViewIds[0]).assertEqual(11);
      expect(ctx.removedHosts.length).assertEqual(1);
    });
  });
}
