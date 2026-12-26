# Statistical methodology

**No statistical or analytical functionality is implemented.** The chart on the Overview
page plots synthetic numbers and applies nothing except a kilogram-to-pound conversion.

These approved standards apply from the first analytical feature on.

## Validation

- Check every calculation against an independent reference.
- Use deterministic synthetic fixtures with known answers.
- Test numerical stability and sensitivity to assumptions.

## Models

- Start with a simple baseline. A complex model must beat it out of sample.
- Evaluate forecasts with a rolling origin, and keep future data out of training.
- Report prediction intervals and check their calibration.
- Record model version, parameters, input range, training cutoff, time and uncertainty for
  each run, so a result can be reproduced.

## Reporting

- Document assumptions, limitations and how missing data is handled.
- Label values as observed, estimated or forecast.
- Do not present an association as a cause.
- Do not create composite scores without a defensible definition.
