import { modifier } from "ember-modifier";

export default modifier((element, [tracker, topic]) => {
  return tracker.observe(element, topic);
});
