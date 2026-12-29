# Changelog

All notable changes to this package are documented in this file. The format is based on
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this package follows
[Semantic Versioning](https://semver.org/). Until 1.0.0, a minor release may change the API.

## 0.1.0

First release. Requires `trooper: ^1.0.0`.

* **`TrooperBuilder`**: loads a source when it appears and shows its data. Data that was
  shown once stays visible during reloads and failures, unless the source discards old data
  (`StalePolicy.discardStaleOnRefresh`). `switching` decides what to show while another key
  or parameter loads. `TrooperBuilder.state` passes the complete `StatefulData`.
  `TrooperBuilder.of` and `.stateOf` take the controller from the scope above, or from their
  `controller` argument, like `BlocBuilder` does with a bloc.
* **`TrooperDefaults`**: loading view, error view and the reaction to a failed refresh,
  declared once for the app.
* **`TrooperScope`**, **`MultiTrooperScope`** and **`context.trooper()`**: create, provide
  and dispose controllers, pause and resume them with the app, and recover them when the
  device is online again.
* **`TrooperMutationBuilder`**: runs a mutation from a button or form, without exceptions
  and double submits.
* **`TrooperListener`**: callbacks for navigation, snack bars and other one-off reactions.
* **`LoadMoreFooter`**: loads the next page of a `LoadMore` feed when it becomes visible.
* **`select`**, **`and`** and **`reload`** on every source without a parameter.
