import Component from "@glimmer/component";
import { tracked } from "@glimmer/tracking";
import { fn } from "@ember/helper";
import { action } from "@ember/object";
import { service } from "@ember/service";
import { popupAjaxError } from "discourse/lib/ajax-error";
import DButton from "discourse/ui-kit/d-button";
import { i18n } from "discourse-i18n";
import exposure from "../../modifiers/personalized-feed-exposure";

export default class PersonalizedFeedReasons extends Component {
  @service personalizedFeedTracker;
  @service router;

  @tracked saving = false;

  get topic() {
    return this.args.outletArgs.topic;
  }

  get isFeed() {
    return (
      this.router.currentRouteName === "personalized" &&
      this.topic.personalized_snapshot
    );
  }

  get reason() {
    const kind = this.topic.personalized_reasons?.[0]?.kind || "fresh";
    return i18n(`personalized_feed.reasons.${kind}`);
  }

  @action
  async feedback(mode, event) {
    event?.stopPropagation();
    this.saving = true;
    try {
      await this.personalizedFeedTracker.feedback(this.topic.id, mode);
    } catch (error) {
      popupAjaxError(error);
    } finally {
      this.saving = false;
    }
  }

  <template>
    {{#if this.isFeed}}
      <span
        class="personalized-feed-reasons"
        data-pf-topic-id={{this.topic.id}}
        data-pf-snapshot={{this.topic.personalized_snapshot}}
        {{exposure this.personalizedFeedTracker this.topic}}
      >
        <span>{{this.reason}}</span>
        <DButton
          @label="personalized_feed.more"
          @action={{fn this.feedback "more"}}
          @disabled={{this.saving}}
          class="btn-flat"
        />
        <DButton
          @label="personalized_feed.less"
          @action={{fn this.feedback "less"}}
          @disabled={{this.saving}}
          class="btn-flat"
        />
        <DButton
          @icon="xmark"
          @title="personalized_feed.dismiss"
          @action={{fn this.feedback "dismiss"}}
          @disabled={{this.saving}}
          class="btn-flat personalized-feed-dismiss"
        />
      </span>
    {{/if}}
  </template>
}
