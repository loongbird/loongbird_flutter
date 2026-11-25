/*
 * Copyright (c) 2026 Huawei Device Co., Ltd. All rights reserved.
 * Use of this source code is governed by a BSD-style license that can be
 * found in the LICENSE_HW file.
 */

import { describe, expect, it, Level } from '@ohos/hypium';
import { WindowArchetype, InitialWindowRect, WindowSizeRequest, WindowConstraints, BoxConstraints } from
  '../../../../../../main/ets/embedding/ohos/windowing/WindowingUtils';
import window from '@ohos.window';

export default function windowArchetypeTest() {
  describe('WindowArchetype.enumValues', () => {
    it('REGULAR is 0', Level.LEVEL0, () => {
      expect(WindowArchetype.REGULAR).assertEqual(0);
    });

    it('DIALOG is 1', Level.LEVEL0, () => {
      expect(WindowArchetype.DIALOG).assertEqual(1);
    });

    it('TOOLTIP is 2', Level.LEVEL0, () => {
      expect(WindowArchetype.TOOLTIP).assertEqual(2);
    });

    it('POPUP is 3', Level.LEVEL0, () => {
      expect(WindowArchetype.POPUP).assertEqual(3);
    });
  });

  describe('InitialWindowRect', () => {
    it('stores the origin and size passed to the constructor', Level.LEVEL1, () => {
      const rect = new InitialWindowRect(12, 34, 560, 480);
      expect(rect.left).assertEqual(12);
      expect(rect.top).assertEqual(34);
      expect(rect.width).assertEqual(560);
      expect(rect.height).assertEqual(480);
    });

    it('defaults to the system-decides origin and size', Level.LEVEL1, () => {
      const rect = new InitialWindowRect(0, 0, 0, 0);
      expect(rect.left).assertEqual(0);
      expect(rect.width).assertEqual(0);
    });
  });

  describe('WindowSizeRequest.toString', () => {
    it('describes a preferred size when one is set', Level.LEVEL1, () => {
      const request = new WindowSizeRequest();
      request.hasPreferredViewSize = true;
      request.preferredViewWidth = 800;
      request.preferredViewHeight = 600;
      expect(request.toString()).assertEqual('set(800x600)');
    });

    it('reports none without a preferred size', Level.LEVEL1, () => {
      const request = new WindowSizeRequest();
      expect(request.toString()).assertEqual('none');
    });

    it('copies fields from an existing request', Level.LEVEL1, () => {
      const source = new WindowSizeRequest();
      source.hasPreferredViewSize = true;
      source.preferredViewWidth = 320;
      source.preferredViewHeight = 240;
      const copy = new WindowSizeRequest(source);
      expect(copy.hasPreferredViewSize).assertTrue();
      expect(copy.preferredViewWidth).assertEqual(320);
      expect(copy.preferredViewHeight).assertEqual(240);
    });
  });

  describe('WindowConstraints.toString', () => {
    it('describes a constraint set and none', Level.LEVEL1, () => {
      const constraints = new WindowConstraints();
      constraints.hasViewConstraints = true;
      constraints.viewMinWidth = 100;
      constraints.viewMinHeight = 50;
      constraints.viewMaxWidth = 800;
      constraints.viewMaxHeight = 600;
      expect(constraints.toString()).assertEqual('set[100,50..800,600]');
      expect(new WindowConstraints().toString()).assertEqual('none');
    });
  });

  describe('BoxConstraints', () => {
    it('satisfied by sizes inside the box only', Level.LEVEL1, () => {
      const box = new BoxConstraints({ width: 100, height: 50 }, { width: 800, height: 600 });
      expect(box.isSatisfiedBy({ width: 400, height: 300 })).assertTrue();
      expect(box.isSatisfiedBy({ width: 99, height: 300 })).assertFalse();
      expect(box.isSatisfiedBy({ width: 400, height: 900 })).assertFalse();
    });

    it('defaults to 0x0 smallest and unbounded biggest', Level.LEVEL1, () => {
      const box = new BoxConstraints(undefined, undefined);
      expect(box.smallest().width).assertEqual(0);
      expect(box.smallest().height).assertEqual(0);
      expect(box.biggest().width).assertEqual(Number.POSITIVE_INFINITY);
      expect(box.isSatisfiedBy({ width: 4096, height: 4096 })).assertTrue();
    });
  });
}
