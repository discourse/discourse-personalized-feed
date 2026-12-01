import Component from "@glimmer/component";
import { tracked } from "@glimmer/tracking";
import { fn } from "@ember/helper";
import { action } from "@ember/object";
import { service } from "@ember/service";
import DMenu from "discourse/float-kit/components/d-menu";
import { popupAjaxError } from "discourse/lib/ajax-error";
import DButton from "discourse/ui-kit/d-button";
import DDropdownMenu from "discourse/ui-kit/d-dropdown-menu";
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
    const source = this.topic.personalized_reasons?.[0]?.kind;
    const kind = [
      "semantic",
      "collaborative",
      "fresh",
      "followed",
      "popular",
    ].includes(source)
      ? source
      : "unknown";
    return i18n(`personalized_feed.reasons.${kind}`);
  }

  @action
  async feedback(closeMenu, mode) {
    if (this.saving) {
      return;
    }
    this.saving = true;
    try {
      await this.personalizedFeedTracker.feedback(this.topic.id, mode, false);
      await closeMenu();
      await this.router.refresh();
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
        <DMenu
          class="btn-flat personalized-feed-options"
          @ariaLabel={{i18n "personalized_feed.options" title=this.topic.title}}
          @icon="ellipsis"
          @identifier="personalized-feed-options"
          @modalForMobile={{true}}
          @title={{i18n "personalized_feed.options" title=this.topic.title}}
        >
          <:content as |menu|>
            <div class="personalized-feed-menu">
              <div class="personalized-feed-menu__reason">
                <h3>{{i18n "personalized_feed.why"}}</h3>
                <p>{{this.reason}}</p>
              </div>
              <DDropdownMenu as |dropdown|>
                <dropdown.item>
                  <DButton
                    class="personalized-feed-more"
                    @action={{fn this.feedback menu.close "more"}}
                    @disabled={{this.saving}}
                    @icon="thumbs-up"
                    @label="personalized_feed.more"
                  />
                </dropdown.item>
                <dropdown.item>
                  <DButton
                    class="personalized-feed-less"
                    @action={{fn this.feedback menu.close "less"}}
                    @disabled={{this.saving}}
                    @icon="thumbs-down"
                    @label="personalized_feed.less"
                  />
                </dropdown.item>
                <dropdown.divider />
                <dropdown.item>
                  <DButton
                    class="personalized-feed-dismiss"
                    @action={{fn this.feedback menu.close "dismiss"}}
                    @disabled={{this.saving}}
                    @icon="eye-slash"
                    @label="personalized_feed.dismiss"
                  />
                </dropdown.item>
              </DDropdownMenu>
            </div>
          </:content>
        </DMenu>
      </span>
    {{/if}}
  </template>
}
