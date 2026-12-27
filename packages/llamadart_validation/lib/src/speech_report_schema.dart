/// Closed schemas for the objects whose contents are not compared to the
/// locked inputs or an independently reconstructed object.
const speechCheckFields = <String, String>{
  'load': '',
  'dispose': '',
  'invalid_input': 'rejected',
  'A01.stt_capabilities': _capability,
  'A02.tts_capabilities': _capability,
  'cancel_immediate':
      'cancelled cancel_latency_ms cancel_after_ms cancel_immediate'
      ' pcm_samples_before_cancel partial_events_before_cancel',
  'cancel':
      'cancelled cancel_latency_ms cancel_after_ms cancel_in_flight'
      ' pcm_samples_before_cancel partial_events_before_cancel'
      ' reference_generation_ms stale_reference_generation_ms $_landing',
  'cancel_latency_bound':
      'samples_ms lead_ms worst_ms budget_ms predicate_passed lead_fraction',
  'immediate_cancel_latency_bound':
      'samples_ms lead_ms worst_ms budget_ms predicate_passed',
  'peak_memory_bound': _peak,
  'interrupt_memory_bound': _peak,
  'leak_slope_bound':
      'measurement skipped skip_reason warmup_cycles'
      ' window_footprint_bytes cycle_growth_bytes slope_bytes_per_cycle'
      ' growth_threshold_bytes predicate_passed confirmation',
  'unload_during_synthesis': _teardown,
  'dispose_during_synthesis': _teardown,
  'max_output_tokens_truncation':
      'reference_tokens transcript_tokens $_truncation',
  'context_size_truncation': 'context_size $_truncation',
  'decode_cancel':
      'frame_cap uncapped_frames overhead_probes warm_up references'
      ' references_before_cancel frames_before_cancel cancel_after_decode_start_ms'
      ' cancel_in_flight completion_state final_events cancel_latency_ms lead_fraction'
      ' noise_multiple margin_floor_fraction reference_decode_ms reference_spread_ms'
      ' margin_ms cancel_overhead_ms reference_remainder_ms cancel_end_ms saved_ms predicate_passed',
};

const _capability =
    'catalog_version pack backend fields engine_backend_name snapshots problems predicate_passed';
const _peak =
    'measurement skipped skip_reason baseline_check baseline_footprint_bytes'
    ' peak_footprint_bytes peak_footprint_growth growth_budget samples predicate_passed';
const _landing =
    'progress_events_before_cancel ms_since_last_progress_at_cancel'
    ' reference_progress_events cancel_after_reference_last_progress';
const _truncation =
    'max_output_tokens reference reference_repeats completion_state'
    ' rejected_with truncated_limit partial_transcript elapsed_ms after_truncation predicate_passed';
const _teardown =
    'teardown in_flight frames_before_teardown completion_state final_events'
    ' teardown_latency_ms teardown_call_ms after_teardown budget_ms predicate_passed';

const speechCleanupFields =
    'immediate_cancel_latency_ms immediate_cancel_after_ms'
    ' cancel_immediate immediate_cancelled cancelled cancel_latency_ms cancel_after_ms'
    ' cancel_in_flight reference_generation_ms stale_reference_generation_ms $_landing';
const speechEdgeFields =
    'contract rationale fixture_bytes sample_rate_hz channels audio_seconds'
    ' rejected_with message transcript reference_repeats wer elapsed_ms predicate_passed';

String speechGenerationFields(String pack) =>
    'predicate_passed elapsed_ms audio_seconds real_time_factor ${switch (pack) {
      'tts' => 'sample_rate_hz channels samples truncated listening_check'
          ' intelligibility first_playable_audio_ms streaming_audio',
      'litert-asr' => 'transcript reference wer first_partial_ms partial_events backend streaming_input',
      _ => 'transcript reference wer first_partial_ms streaming_input',
    }}';
