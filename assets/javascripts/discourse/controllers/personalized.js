import { tracked } from "@glimmer/tracking";
import Controller from "@ember/controller";
import { action } from "@ember/object";
import { cancel } from "@ember/runloop";
import { service } from "@ember/service";
import { ajax } from "discourse/lib/ajax";
import { popupAjaxError } from "discourse/lib/ajax-error";
import BulkSelectHelper from "discourse/lib/bulk-select-helper";
import { wantsNewWindow } from "discourse/lib/intercept-click";
import discourseLater from "discourse/lib/later";
import { TOPIC_URL_REGEXP } from "discourse/lib/url";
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
  @service site;
  @service messageBus;
  @service router;
  @service personalizedFeedTracker;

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
    if (!this.isFallbackFeed || !this.model.personalizedFeedStatus) {
      return null;
    }
    const status = this.recommendationsReady ? "ready" : this.preparationStatus;
    return FALLBACK_STATUSES.includes(status)
      ? `personalized_feed.fallback.${status}`
      : null;
  }

  get preparationStatus() {
    const feedStatus = this.model?.personalizedFeedStatus;
    if (this.preparationFailed || !feedStatus) {
      return "failed";
    }
    if (this.preparationDelayed) {
      return "delayed";
    }
    const status = feedStatus.preparation_status;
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

  get needsInterest() {
    return this.preparationStatus === "no_history";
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
    if (this.model?.personalizedFeedStatus?.preparation_status === "pending") {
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
      const feedStatus = await ajax("/personalized-feed/status.json");
      if (generation !== this.#generation) {
        return;
      }
      this.model.set("personalizedFeedStatus", feedStatus);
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
    const model = this.model;
    let changed = false;
    let closed = false;
    const refresh = () => {
      if (
        closed &&
        changed &&
        model === this.model &&
        this.router.currentRouteName === "personalized"
      ) {
        this.router.refresh();
      }
    };
    await this.modal.show(PersonalizedFeedPreferencesModal, {
      model: {
        onChange() {
          changed = true;
          refresh();
        },
      },
    });
    closed = true;
    refresh();
  }

  @action
  trackTopicClick(event) {
    if (event.type === "auxclick" && event.button !== 1) {
      return;
    }
    const keyboard = event.type === "keydown";
    const newWindow = wantsNewWindow(event);
    if (keyboard && (event.key !== "Enter" || !newWindow)) {
      return;
    }
    if (this.bulkSelectHelper.bulkSelectEnabled && !newWindow) {
      return;
    }
    const evidence = event.target
      .closest(".topic-list-item")
      ?.querySelector("[data-pf-topic-id]");
    if (!evidence) {
      return;
    }

    const { pfTopicId, pfSnapshot } = evidence.dataset;
    const link = event.target.closest("a[href]");
    const topicLink =
      link?.origin === window.location.origin &&
      (link.dataset.topicId === pfTopicId ||
        TOPIC_URL_REGEXP.exec(link.pathname)?.[2] === pfTopicId);
    // Match TopicList::Item's full-row taps on mobile. Buttons, user
    // cards, categories and tags are separate actions inside the row.
    const mobileTap =
      this.site.mobileView &&
      !newWindow &&
      event.target.matches(
        ".topic-list-data, .main-link, .right, .topic-item-stats, .topic-item-stats__category-tags, .discourse-tags"
      );
    if (
      topicLink ||
      mobileTap ||
      (keyboard && event.target.matches(".topic-list-item"))
    ) {
      this.personalizedFeedTracker.record(
        Number(pfTopicId),
        pfSnapshot,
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
    if (!this.#awaitingRecommendations() || this.recommendationsReady) {
      return;
    }
    cancel(this.#pollTimer);
    this.preparationDelayed = false;
    this.preparationFailed = false;
    this.#pollAttempts = 0;
    await this.#pollPreparation(++this.#generation);
  }

  #awaitingRecommendations() {
    return !this.hasTopics || this.isFallbackFeed;
  }

  #continuePreparation(generation) {
    if (generation !== this.#generation || !this.#awaitingRecommendations()) {
      return;
    }
    const status = this.model?.personalizedFeedStatus?.preparation_status;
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
      const feedStatus = await ajax("/personalized-feed/status.json");
      if (generation !== this.#generation || !this.#awaitingRecommendations()) {
        return;
      }
      this.model.set("personalizedFeedStatus", feedStatus);
      this.#continuePreparation(generation);
    } catch {
      if (generation === this.#generation) {
        this.preparationFailed = true;
      }
    }
  }
}
