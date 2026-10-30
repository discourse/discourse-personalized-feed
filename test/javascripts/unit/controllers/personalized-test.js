import EmberObject from "@ember/object";
import { settled } from "@ember/test-helpers";
import { setupTest } from "ember-qunit";
import { module, test } from "qunit";
import sinon from "sinon";
import pretender, { response } from "discourse/tests/helpers/create-pretender";

module("Unit | Controller | personalized", function (hooks) {
  setupTest(hooks);

  hooks.beforeEach(function () {
    this.controller = this.owner.lookup("controller:personalized");
    this.controller.model = EmberObject.create({
      topics: [],
      personalizedFeedPreferences: { preparation_status: "pending" },
    });
    this.refresh = sinon.stub(this.controller.router, "refresh");
  });

  hooks.afterEach(function () {
    this.controller.stopPreparation();
    this.refresh.restore();
  });

  test("leaving cancels a scheduled status request", async function (assert) {
    let requests = 0;
    pretender.get("/personalized-feed/preferences.json", () => {
      requests++;
      return response({ preparation_status: "ready" });
    });

    this.controller.startPreparation();
    const route = this.owner.lookup("route:personalized");
    route.controller = this.controller;
    route.deactivate();
    await settled();

    assert.strictEqual(requests, 0);
    assert.false(this.refresh.called);
  });

  test("ignores an in-flight response after leaving the route", async function (assert) {
    const originalPreferences =
      this.controller.model.personalizedFeedPreferences;
    pretender.get("/personalized-feed/preferences.json", () => {
      this.controller.stopPreparation({ reset: true });
      return response({ preparation_status: "ready" });
    });

    this.controller.startPreparation();
    await settled();

    assert.strictEqual(
      this.controller.model.personalizedFeedPreferences,
      originalPreferences
    );
    assert.false(this.refresh.called);
  });

  test("does not replace topics delivered while a status request is in flight", async function (assert) {
    pretender.get("/personalized-feed/preferences.json", () => {
      this.controller.model.set("topics", [{ id: 42 }]);
      return response({ preparation_status: "ready" });
    });

    this.controller.startPreparation();
    await settled();

    assert.false(this.refresh.called);
    assert.deepEqual(this.controller.model.topics, [{ id: 42 }]);
  });
});
