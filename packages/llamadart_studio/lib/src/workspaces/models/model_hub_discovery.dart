part of 'model_hub_workspace_view.dart';

enum _ModelHubSection { browse, onDevice, huggingFace }

extension _ModelHubDiscovery on _ModelHubWorkspaceViewState {
  void _resetFilters(StudioDependencies deps) {
    _searchController.clear();
    deps.modelHubController.resetBrowseFilters();
  }

  Widget _buildDiscovery(
    BuildContext context,
    StudioDependencies deps,
    ModelHubState state,
    StudioRuntimeSnapshot runtime,
  ) {
    final palette = StudioPalette.of(context);
    final hub = deps.modelHubController;
    final isRemote = _section == _ModelHubSection.huggingFace;
    final onDevice = _section == _ModelHubSection.onDevice;
    final filters = state.browseFilters;
    final models = isRemote
        ? const <StudioModelDescriptor>[]
        : hub.browseModels(
            capabilities: filters.capabilities,
            format: filters.format,
            computeDevice: filters.computeDevice,
            installedOnly: filters.installedOnly || onDevice,
            sort: filters.sort,
          );
    final canAddModel =
        state.activatingDescriptor == null && !runtime.isLoading;
    return LayoutBuilder(
      builder: (context, constraints) {
        return ListView(
          key: const PageStorageKey<String>('model_hub_scroll'),
          padding: EdgeInsets.all(constraints.maxWidth < 600 ? 16 : 22),
          children: <Widget>[
            Wrap(
              spacing: 12,
              runSpacing: 12,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                Text(
                  'Model Hub',
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                    color: palette.textPrimary,
                  ),
                ),
                OutlinedButton.icon(
                  key: const Key('open_cache_sheet_button'),
                  onPressed: () => _showCacheManagerSheet(context),
                  icon: const Icon(Icons.storage_rounded, size: 16),
                  label: const Text('Model storage'),
                ),
                OutlinedButton.icon(
                  key: const Key('open_custom_model_button'),
                  onPressed: canAddModel
                      ? () => _showCustomModelDialog(context)
                      : null,
                  icon: const Icon(Icons.add_rounded, size: 16),
                  label: const Text('Add model'),
                ),
              ],
            ),
            if (!deps.isWeb &&
                hub.androidNpu.vendor == LiteRtLmNpuVendor.mediaTek) ...[
              const SizedBox(height: 12),
              Card(
                margin: EdgeInsets.zero,
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'MediaTek MT6989 NPU',
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                      const SizedBox(height: 6),
                      const Text(
                        'This model is an experimental preview pending '
                        'semantic qualification (#2455). Accept the publisher’s '
                        'terms before obtaining ${StudioAndroidNpu.mediaTekFilename}, '
                        'then import it as a local file. Studio '
                        'verifies the checksum before loading it.',
                      ),
                      const SizedBox(height: 8),
                      OutlinedButton(
                        key: const Key('model_hub_import_mt6989'),
                        onPressed: canAddModel
                            ? () => _showCustomModelDialog(context)
                            : null,
                        child: const Text('Import MT6989 model'),
                      ),
                    ],
                  ),
                ),
              ),
            ],
            const SizedBox(height: 18),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                for (final section in _ModelHubSection.values)
                  ChoiceChip(
                    key: Key('model_hub_section_${section.name}'),
                    label: Text(switch (section) {
                      _ModelHubSection.browse => 'Browse',
                      _ModelHubSection.onDevice =>
                        deps.isWeb ? 'Downloaded' : 'On device',
                      _ModelHubSection.huggingFace => 'Hugging Face',
                    }),
                    selected: _section == section,
                    onSelected: (_) =>
                        _updateDiscovery(() => _section = section),
                  ),
              ],
            ),
            if (state.activatingDescriptor != null ||
                runtime.isLoading &&
                    runtime.activeDescriptor != null) ...<Widget>[
              const SizedBox(height: 16),
              ModelLoadProgressBanner(
                descriptor:
                    state.activatingDescriptor ?? runtime.activeDescriptor!,
                preparing: !runtime.isLoading,
              ),
            ],
            const SizedBox(height: 16),
            TextField(
              key: const Key('model_hub_search_field'),
              controller: _searchController,
              onChanged: deps.modelHubController.setSearchQuery,
              onSubmitted: isRemote
                  ? deps.modelHubController.searchHuggingFace
                  : null,
              decoration: InputDecoration(
                hintText: isRemote
                    ? 'Search repositories on Hugging Face'
                    : 'Search name, size, publisher or filename',
                prefixIcon: const Icon(Icons.search_rounded),
                suffixIcon: state.searchQuery.isEmpty
                    ? null
                    : IconButton(
                        tooltip: 'Clear search',
                        onPressed: () {
                          _searchController.clear();
                          deps.modelHubController.setSearchQuery('');
                        },
                        icon: const Icon(Icons.close_rounded),
                      ),
              ),
            ),
            const SizedBox(height: 12),
            if (isRemote)
              ..._buildHuggingFace(context, deps, state, runtime)
            else ...<Widget>[
              Text(
                '${models.length} ${models.length == 1 ? 'model' : 'models'}${_section == _ModelHubSection.onDevice ? ' on device' : ' available'}',
                key: const Key('model_hub_result_count'),
                style: TextStyle(color: palette.textSecondary),
              ),
              ..._buildFilters(context, deps, state, onDevice: onDevice),
              const SizedBox(height: 12),
              if (models.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 32),
                  child: Column(
                    children: <Widget>[
                      const Icon(Icons.search_off_rounded, size: 32),
                      const SizedBox(height: 12),
                      const Text('No models match your filters.'),
                      TextButton(
                        onPressed: () => _resetFilters(deps),
                        child: const Text('Clear filters'),
                      ),
                      TextButton(
                        onPressed: () => _updateDiscovery(
                          () => _section = _ModelHubSection.huggingFace,
                        ),
                        child: const Text('Search Hugging Face instead'),
                      ),
                    ],
                  ),
                )
              else
                _buildModelGrid(
                  context: context,
                  deps: deps,
                  hubState: state,
                  runtime: runtime,
                  models: models,
                ),
            ],
          ],
        );
      },
    );
  }

  List<Widget> _buildFilters(
    BuildContext context,
    StudioDependencies deps,
    ModelHubState state, {
    required bool onDevice,
  }) {
    final hub = deps.modelHubController;
    final filters = state.browseFilters;
    final activeFilterCount =
        (state.searchQuery.trim().isEmpty ? 0 : 1) +
        (state.selectedCategory == null ? 0 : 1) +
        (filters.format == null ? 0 : 1) +
        (filters.computeDevice == ComputeDevice.auto ? 0 : 1) +
        (filters.installedOnly && !onDevice ? 1 : 0) +
        filters.capabilities.length;

    return [
      Wrap(
        spacing: 8,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          TextButton.icon(
            key: const Key('model_hub_filter_toggle'),
            onPressed: () =>
                _updateDiscovery(() => _filtersExpanded = !_filtersExpanded),
            icon: Icon(
              _filtersExpanded ? Icons.expand_less_rounded : Icons.tune_rounded,
            ),
            label: const Text('Filters & sort'),
          ),
          if (activeFilterCount > 0) Text('$activeFilterCount active'),
          if (activeFilterCount > 0 || filters.sort != ModelHubSort.recommended)
            TextButton(
              key: const Key('model_hub_reset'),
              onPressed: () => _resetFilters(deps),
              child: const Text('Reset'),
            ),
        ],
      ),
      Wrap(
        spacing: 8,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          for (final format in ModelFormat.values)
            ChoiceChip(
              key: Key('model_hub_runtime_${format.name}'),
              label: Text(format == ModelFormat.gguf ? 'GGUF' : 'LiteRT-LM'),
              selected: filters.format == format,
              onSelected: (selected) => hub.updateBrowseFilters(
                format: format,
                clearFormat: !selected,
              ),
            ),
          if (!onDevice)
            FilterChip(
              key: const Key('model_hub_installed_only'),
              label: Text(deps.isWeb ? 'Downloaded only' : 'Installed only'),
              selected: filters.installedOnly,
              onSelected: (selected) =>
                  hub.updateBrowseFilters(installedOnly: selected),
            ),
          if (onDevice)
            IconButton(
              tooltip: 'Rescan local model directories',
              onPressed: hub.refreshCacheInventory,
              icon: const Icon(Icons.refresh_rounded),
            ),
          if (onDevice && !deps.isWeb && !deps.isMobile)
            OutlinedButton.icon(
              key: const Key('add_model_folder_button'),
              onPressed: () => _pickAndAddModelFolder(context),
              icon: const Icon(Icons.create_new_folder_outlined, size: 16),
              label: const Text('Add Folder'),
            ),
        ],
      ),
      if (_filtersExpanded) ...[
        const SizedBox(height: 12),
        Text('Hardware fit', style: Theme.of(context).textTheme.titleSmall),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            for (final (device, label, tooltip) in const [
              (ComputeDevice.gpu, 'GPU', 'Estimated full GPU memory fit'),
              (
                ComputeDevice.npu,
                'NPU',
                'Eligible Android chat models with a system RAM check for GGUF',
              ),
              (ComputeDevice.cpu, 'CPU', 'Estimated system RAM fit'),
            ])
              ChoiceChip(
                key: Key('model_hub_compute_${device.name}'),
                label: Text(label),
                tooltip: tooltip,
                selected: filters.computeDevice == device,
                onSelected: deps.isWeb && device != ComputeDevice.gpu
                    ? null
                    : (selected) => hub.updateBrowseFilters(
                        computeDevice: selected ? device : ComputeDevice.auto,
                      ),
              ),
          ],
        ),
        const SizedBox(height: 12),
        Text('Capabilities', style: Theme.of(context).textTheme.titleSmall),
        Wrap(
          key: const Key('model_hub_capability'),
          spacing: 8,
          runSpacing: 4,
          children: [
            for (final capability in ModelHubCapability.values)
              FilterChip(
                key: Key('model_hub_capability_${capability.name}'),
                label: Text(capability.label),
                selected: filters.capabilities.contains(capability),
                onSelected: (selected) => hub.updateBrowseFilters(
                  capabilities: {
                    for (final current in hub.state.browseFilters.capabilities)
                      if (current != capability) current,
                    if (selected) capability,
                  },
                ),
              ),
          ],
        ),
        const SizedBox(height: 12),
        Text('Modalities', style: Theme.of(context).textTheme.titleSmall),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            for (final category in StudioModelCategory.values)
              ChoiceChip(
                label: Text(category.label),
                selected: state.selectedCategory == category,
                onSelected: (selected) =>
                    hub.selectCategory(selected ? category : null),
              ),
          ],
        ),
        const SizedBox(height: 12),
        Text('Sort by', style: Theme.of(context).textTheme.titleSmall),
        Align(
          alignment: Alignment.centerLeft,
          child: SizedBox(
            width: 280,
            child: DropdownButton<ModelHubSort>(
              key: const Key('model_hub_sort'),
              value: filters.sort,
              isExpanded: true,
              items: [
                for (final sort in ModelHubSort.values)
                  DropdownMenuItem(
                    value: sort,
                    child: Text(sort.label, overflow: TextOverflow.ellipsis),
                  ),
              ],
              onChanged: (value) => hub.updateBrowseFilters(sort: value),
            ),
          ),
        ),
      ],
      const SizedBox(height: 8),
    ];
  }

  List<Widget> _buildHuggingFace(
    BuildContext context,
    StudioDependencies deps,
    ModelHubState state,
    StudioRuntimeSnapshot runtime,
  ) => <Widget>[
    Align(
      alignment: Alignment.centerLeft,
      child: FilledButton.tonalIcon(
        key: const Key('model_hub_search_hf'),
        onPressed: state.isSearchingHf
            ? null
            : () => deps.modelHubController.searchHuggingFace(
                _searchController.text,
              ),
        icon: state.isSearchingHf
            ? const SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const Icon(Icons.travel_explore_rounded, size: 18),
        label: const Text('Search HF Hub'),
      ),
    ),
    const SizedBox(height: 12),
    const Text(
      'Community repositories. Review model requirements before downloading.',
    ),
    if (state.hfErrorMessage != null)
      Text(
        state.hfErrorMessage!,
        style: TextStyle(color: StudioPalette.of(context).danger),
      ),
    if (!state.isSearchingHf && state.hfResults.isEmpty)
      const Padding(
        padding: EdgeInsets.symmetric(vertical: 24),
        child: Text(
          'Search by model family or repository name to explore more models.',
        ),
      ),
    for (final hit in state.hfResults)
      _HuggingFaceRepoTile(
        hit: hit,
        canActivate: state.activatingDescriptor == null && !runtime.isLoading,
        isExpanded: state.expandedRepoId == hit.repoId,
        isLoading: state.expandedRepoId == hit.repoId && state.isSearchingHf,
        files: state.expandedRepoId == hit.repoId
            ? state.expandedRepoFiles
            : const <StudioModelDescriptor>[],
        onTapRepo: () =>
            deps.modelHubController.expandHuggingFaceRepo(hit.repoId),
        onActivateFile: (file) => _activateDescriptor(context, file),
      ),
  ];
}
