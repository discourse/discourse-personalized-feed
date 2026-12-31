import { modifier } from "ember-modifier";

export default modifier((element, [tracker, topicId, snapshot]) => {
  return tracker.observe(element, topicId, snapshot);
});
