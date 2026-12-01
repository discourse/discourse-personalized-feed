import { tracked } from "@glimmer/tracking";
import Controller from "@ember/controller";
import { action } from "@ember/object";
import { cancel } from "@ember/runloop";
import { service } from "@ember/service";
import { ajax } from "discourse/lib/ajax";
import { popupAjaxError } from "discourse/lib/ajax-error";
import BulkSelectHelper from "discourse/lib/bulk-select-helper";
import discourseLater from "discourse/lib/later";
import { i18n } from "discourse-i18n";
import PersonalizedFeedPreferencesModal from "../components/personalized-feed-preferences-modal";

const FILL_KINDS = ["followed", "popular"];
const FALLBACK_STATUSES = [
  "ready",
  "pending",
  "delayed",
  "failed",
  "no_history",
  "no_matches",
  "unavailable",
];

export default class PersonalizedController extends Controller {
  @service currentUser;
  @service modal;
  @service messageBus;
  @service router;
  @service personalizedFeedTracker;

  @tracked switchingMethod = false;
  @tracked preparationDelayed = false;
  @tracked preparationFailed = false;
  @tracked recommendationsReady = false;
  @tracked retryingPreparation = false;

  bulkSelectHelper = new BulkSelectHelper(this);

  #onPreparationMessage = () => this.#preparationUpdated();
  #generation = 0;
  #pollAttempts = 0;
  #pollTimer;
  #refreshedForReadiness = false;

  willDestroy() {
    this.stopPreparation();
    super.willDestroy(...arguments);
  }

  get canBulkSelect() {
    return this.currentUser?.canManageTopic;
  }

  get canChooseMethod() {
    return this.model?.personalizedFeedPreferences?.can_choose_method;
  }

  get recommendationMethods() {
    return ["collaborative", "semantic"].map((method) => ({
      value: method,
      label: i18n(`personalized_feed.method.${method}`),
      disabled: this.switchingMethod,
    }));
  }

  get recommendationMethod() {
    return this.model?.personalizedFeedPreferences?.recommendation_method;
  }

  get canTuneFeed() {
    return (
      this.model?.personalizedFeedPreferences?.recommendation_method ===
      "semantic"
    );
  }

  get hasTopics() {
    return this.model?.topics?.length > 0;
  }

  get isFallbackFeed() {
    return (
      this.hasTopics &&
      this.model.topics.every((topic) =>
        FILL_KINDS.includes(topic.personalized_reasons?.[0]?.kind)
      )
    );
  }

  get fallbackNotice() {
    if (!this.isFallbackFeed || !this.model.personalizedFeedPreferences) {
      return null;
    }
    const status = this.recommendationsReady ? "ready" : this.preparationStatus;
    return FALLBACK_STATUSES.includes(status)
      ? `personalized_feed.fallback.${status}`
      : null;
  }

  get preparationStatus() {
    const preferences = this.model?.personalizedFeedPreferences;
    if (this.preparationFailed || !preferences) {
      return "failed";
    }
    if (this.preparationDelayed) {
      return "delayed";
    }
    const status = preferences.preparation_status;
    return status === "ready" ? "no_matches" : status || "unavailable";
  }

  get preparationTitle() {
    return `personalized_feed.preparation.${this.preparationStatus}.title`;
  }

  get preparationDescription() {
    return `personalized_feed.preparation.${this.preparationStatus}.description`;
  }

  get isPreparing() {
    return this.preparationStatus === "pending";
  }

  get canRetryPreparation() {
    return ["delayed", "failed"].includes(this.preparationStatus);
  }

  startPreparation() {
    this.stopPreparation();
    if (this.currentUser) {
      this.messageBus.subscribe(
        `/personalized-feed/${this.currentUser.id}`,
        this.#onPreparationMessage
      );
    }
    this.preparationDelayed = false;
    this.preparationFailed = false;
    this.recommendationsReady = false;
    this.retryingPreparation = false;
    this.#pollAttempts = 0;
    if (
      this.model?.personalizedFeedPreferences?.preparation_status === "pending"
    ) {
      this.#refreshedForReadiness = false;
    }
    this.#continuePreparation(this.#generation);
  }

  stopPreparation({ reset = false } = {}) {
    if (this.currentUser) {
      this.messageBus.unsubscribe(
        `/personalized-feed/${this.currentUser.id}`,
        this.#onPreparationMessage
      );
    }
    cancel(this.#pollTimer);
    this.#pollTimer = null;
    this.#generation++;
    if (reset) {
      this.#refreshedForReadiness = false;
      this.retryingPreparation = false;
    }
  }

  @action
  async selectMethod(method) {
    if (this.switchingMethod || method === this.recommendationMethod) {
      return;
    }
    this.switchingMethod = true;
    try {
      await ajax("/personalized-feed/preferences.json", {
        type: "PUT",
        data: { method },
      });
      await this.router.refresh();
    } catch (error) {
      popupAjaxError(error);
    } finally {
      this.switchingMethod = false;
    }
  }

  @action
  async retryPreparation() {
    if (this.retryingPreparation) {
      return;
    }
    this.stopPreparation();
    const generation = this.#generation;
    this.retryingPreparation = true;
    this.preparationFailed = false;
    try {
      await ajax("/personalized-feed/prepare.json", { type: "POST" });
      if (generation !== this.#generation) {
        return;
      }
      const preferences = await ajax("/personalized-feed/status.json");
      if (generation !== this.#generation) {
        return;
      }
      this.model.set("personalizedFeedPreferences", preferences);
      this.#refreshedForReadiness = false;
      this.retryingPreparation = false;
      this.startPreparation();
    } catch {
      if (generation === this.#generation) {
        this.preparationFailed = true;
        this.retryingPreparation = false;
      }
    }
  }

  @action
  showRecommendations() {
    this.#refreshedForReadiness = true;
    this.recommendationsReady = false;
    return this.router.refresh();
  }

  @action
  async tuneFeed() {
    await this.modal.show(PersonalizedFeedPreferencesModal);
    this.router.refresh();
  }

  @action
  trackTopicClick(event) {
    if (event.type === "auxclick" && event.button !== 1) {
      return;
    }
    const link = event.target.closest(".raw-topic-link, a.title");
    const evidence = link
      ?.closest(".topic-list-item")
      ?.querySelector("[data-pf-topic-id]");
    if (evidence) {
      this.personalizedFeedTracker.record(
        Number(evidence.dataset.pfTopicId),
        evidence.dataset.pfSnapshot,
        "opened"
      );
      this.personalizedFeedTracker.flush();
    }
  }

  @action
  async undoDismiss() {
    try {
      await this.personalizedFeedTracker.feedback(
        this.personalizedFeedTracker.lastDismissed,
        "undo"
      );
    } catch (error) {
      popupAjaxError(error);
    }
  }

  async #preparationUpdated() {
    const generation = this.#generation;
    if (this.switchingMethod) {
      return;
    }
    try {
      const preferences = await ajax("/personalized-feed/status.json");
      if (generation !== this.#generation) {
        return;
      }
      if (preferences.recommendation_method !== this.recommendationMethod) {
        this.router.refresh();
        return;
      }
      this.model.set("personalizedFeedPreferences", preferences);
      if (this.#awaitingRecommendations()) {
        cancel(this.#pollTimer);
        this.preparationDelayed = false;
        this.preparationFailed = false;
        this.#continuePreparation(generation);
      }
    } catch {
      // Polling remains available when a notification cannot be resolved.
    }
  }

  #awaitingRecommendations() {
    return !this.hasTopics || this.isFallbackFeed;
  }

  #continuePreparation(generation) {
    if (generation !== this.#generation || !this.#awaitingRecommendations()) {
      return;
    }
    const status = this.model?.personalizedFeedPreferences?.preparation_status;
    if (status === "ready" && !this.#refreshedForReadiness) {
      if (this.hasTopics) {
        // A populated list is only replaced when the reader asks for it.
        this.recommendationsReady = true;
        return;
      }
      this.#refreshedForReadiness = true;
      this.#pollTimer = discourseLater(() => {
        if (generation === this.#generation && !this.hasTopics) {
          this.router.refresh();
        }
      }, 0);
    } else if (status === "pending") {
      if (this.#pollAttempts >= 15) {
        this.preparationDelayed = true;
        return;
      }
      this.#pollTimer = discourseLater(
        () => this.#pollPreparation(generation),
        2000
      );
    }
  }

  async #pollPreparation(generation) {
    if (generation !== this.#generation || !this.#awaitingRecommendations()) {
      return;
    }
    this.#pollAttempts++;
    try {
      const preferences = await ajax("/personalized-feed/status.json");
      if (generation !== this.#generation || !this.#awaitingRecommendations()) {
        return;
      }
      this.model.set("personalizedFeedPreferences", preferences);
      this.#continuePreparation(generation);
    } catch {
      if (generation === this.#generation) {
        this.preparationFailed = true;
      }
    }
  }
}
