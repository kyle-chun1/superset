export interface PlannedModule {
  path: string
  title: string
  summary: string
  milestone: string
  capabilities: string[]
}

export const plannedModules: PlannedModule[] = [
  {
    path: '/running',
    title: 'Running',
    summary: 'Activity history, cardiovascular trends and training volume.',
    milestone: 'M3, once Garmin access is verified in M1.3',
    capabilities: [
      'Distance, duration, pace, elevation, cadence and heart rate for each run',
      'Lap splits and single-activity inspection',
      'Weekly and monthly volume, and intensity distribution',
    ],
  },
  {
    path: '/strength',
    title: 'Strength',
    summary: 'Workout logging, templates, exercise history and performance.',
    milestone: 'M4',
    capabilities: [
      'Set-by-set logging with repetitions, weight and optional reps in reserve',
      'An exercise library with muscle groups, and reusable templates',
      'Training volume and estimated one-rep max trends',
    ],
  },
  {
    path: '/recovery',
    title: 'Recovery',
    summary: 'Sleep, resting heart rate, HRV and other physiological observations.',
    milestone: 'M3, once Garmin access is verified in M1.3',
    capabilities: [
      'Sleep duration and stages',
      'Resting heart rate and HRV against your own baseline',
      'Training load alongside the recovery that follows it',
    ],
  },
  {
    path: '/body',
    title: 'Body',
    summary: 'Body measurements, goals, trends and forecasts.',
    milestone: 'M4, with forecasts in M5',
    capabilities: [
      'Weight, waist and optional body composition logging',
      'Current and past goals',
      'Smoothed trends shown beside the original measurements',
    ],
  },
  {
    path: '/nutrition',
    title: 'Nutrition',
    summary: 'Food library, meal logging, targets and intake history.',
    milestone: 'M4',
    capabilities: [
      'A personal food library and reusable meals',
      'Calories, protein, carbohydrate and fat by day',
      'Past entries that stay fixed when a food is edited later',
    ],
  },
  {
    path: '/schedule',
    title: 'Schedule',
    summary: 'Calendar commitments, training plans and planned sessions.',
    milestone: 'M6',
    capabilities: [
      'Read-only Google Calendar events',
      'Internal training plans',
      'Planned sessions compared with completed ones',
    ],
  },
  {
    path: '/analytics',
    title: 'Analytics',
    summary: 'Statistical estimates, forecasts, diagnostics and methodology.',
    milestone: 'M5',
    capabilities: [
      'Weight trend and energy balance estimates',
      'Forecasts with prediction intervals',
      'Model diagnostics and documented methods',
    ],
  },
]

export const destinations: { path: string; title: string }[] = [
  { path: '/', title: 'Overview' },
  ...plannedModules,
  { path: '/settings', title: 'Settings' },
]
