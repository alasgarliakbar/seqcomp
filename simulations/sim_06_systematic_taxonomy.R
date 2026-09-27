# =============================================================================
# Tier A: DGP Generator and Oracle-Kelly Benchmark
# =============================================================================

devtools::load_all()

#' Generate generic bounded score differences
#' 
#' @param T_ Integer. Time horizon.
#' @param mu_fn Function `f(t)`. True pre-truncation mean at step `t`.
#' @param c_fn Function `f(t)`. True predictable bound at step `t`.
#' @param rho Numeric. AR(1) autocorrelation coefficient.
#' @param sd_scale Numeric. Noise standard deviation.
#' @return A list with d_t (score diff), c_t (bounds), and mu_t (true mean).
simulate_dt <- function(T_, mu_fn, c_fn, rho = 0, sd_scale = 1) {
  mu  <- vapply(seq_len(T_), mu_fn, numeric(1))
  c_t <- vapply(seq_len(T_), c_fn, numeric(1))
  
  eps <- numeric(T_)
  eps[1] <- rnorm(1, sd = sd_scale)
  if (T_ > 1) {
    for (t in 2:T_) {
      eps[t] <- rho * eps[t - 1] + rnorm(1, sd = sd_scale * sqrt(1 - rho^2))
    }
  }
  
  # The strict Prop 3.2 bounded contract
  d_t <- pmin(pmax(mu + eps, -c_t / 2), c_t / 2)   
  
  list(d_t = d_t, c_t = c_t, mu_t = mu, eps_t = eps, sd = sd_scale, rho = rho)
}

#' Compute the Oracle-Kelly Optimal Lambda
#' 
#' Because the DGP is a truncated normal, we use exact numerical integration 
#' of the expected log-wealth to find the theoretically perfect bet.
#' 
#' @param mu Numeric. True mean of the un-truncated process.
#' @param sigma Numeric. True SD of the un-truncated process.
#' @param c_t Numeric. The truncation bound.
#' @return The optimal lambda in [0, 1/c_t).
oracle_kelly_lambda <- function(mu, sigma, c_t) {
  # If mean is <= 0, the optimal Kelly bet for a positive score diff is 0
  if (mu <= 0) return(0)
  
  obj_fn <- function(lam) {
    # Region 1: Lower truncation (x <= -c_t/2)
    p_lower <- pnorm(-c_t / 2, mean = mu, sd = sigma)
    val_lower <- p_lower * log(1 - lam * c_t / 2)
    
    # Region 2: Upper truncation (x >= c_t/2)
    p_upper <- pnorm(c_t / 2, mean = mu, sd = sigma, lower.tail = FALSE)
    val_upper <- p_upper * log(1 + lam * c_t / 2)
    
    # Region 3: Un-truncated middle (-c_t/2 < x < c_t/2)
    integrand <- function(x) {
      log(1 + lam * x) * dnorm(x, mean = mu, sd = sigma)
    }
    val_middle <- integrate(integrand, lower = -c_t / 2, upper = c_t / 2)$value
    
    # Return negative expected log-wealth for minimization
    -(val_lower + val_upper + val_middle)
  }
  
  # Optimize lambda between 0 and (almost) 1/c_t
  # Max limit is 0.9999 / c_t to prevent evaluating log(0) at the boundary
  res <- optimize(obj_fn, interval = c(0, 0.9999 / c_t))
  return(res$minimum)
}

# --- 2. The Pairwise Harness ---
evaluate_pairwise <- function(sim_data, alpha = 0.05) {
  T_ <- length(sim_data$d_t)
  d_t <- sim_data$d_t
  c_t <- sim_data$c_t
  
  # Compute true conditional mean and SD for the Oracle
  eps_lag1 <- c(0, sim_data$eps_t[-T_])                  # eps_{t-1}, eps_0 := 0
  cond_mu  <- sim_data$mu_t + sim_data$rho * eps_lag1    # E[d_t | F_{t-1}]
  cond_sd  <- sim_data$sd * sqrt(1 - sim_data$rho^2)     # SD[d_t | F_{t-1}]
  
  # Compute lambdas
  lam_naive  <- 1 / (2 * c_t)
  lam_agrapa <- lambda_betting_agrapa(d_t, c_t)
  lam_ons    <- lambda_betting_ons(d_t, c_t)
  lam_oracle <- vapply(seq_len(T_), function(t) {
    oracle_kelly_lambda(cond_mu[t], cond_sd, c_t[t])
  }, numeric(1))
  
  # Compute E-processes (Wealth)
  e_naive  <- cumprod(1 + lam_naive * d_t)
  e_agrapa <- cumprod(1 + lam_agrapa * d_t)
  e_ons    <- cumprod(1 + lam_ons * d_t)
  e_oracle <- cumprod(1 + lam_oracle * d_t)
  
  # Helper for max drawdown
  get_mdd <- function(e) {
    running_max <- cummax(e)
    drawdowns <- running_max / e
    max(drawdowns)
  }
  
  # Compile results
  res <- list(
    E = data.frame(Naive = e_naive, aGRAPA = e_agrapa, ONS = e_ons, Oracle = e_oracle),
    Lam = data.frame(Naive = lam_naive, aGRAPA = lam_agrapa, ONS = lam_ons, Oracle = lam_oracle),
    MDD = c(Naive = get_mdd(e_naive), aGRAPA = get_mdd(e_agrapa), ONS = get_mdd(e_ons), Oracle = get_mdd(e_oracle))
  )
  return(res)
}

# --- 3. Scenario 1: ONS-m Staleness (The Late Structural Break) ---
set.seed(2027)
T_sim <- 1000
N_runs <- 200

# DGP: Modest advantage for 600 days, then a massive structural break
mu_break <- function(t) if (t <= 600) 0.10 else 0.40
c_const_fn <- function(t) 2.0

cat(sprintf("Simulating Scenario 1: Late Structural Break over %d paths...\n", N_runs))

# Pre-allocate storage
E_all <- array(NA, dim = c(T_sim, 4, N_runs), dimnames = list(NULL, c("Naive", "aGRAPA", "ONS", "Oracle"), NULL))
Lam_all <- array(NA, dim = c(T_sim, 4, N_runs), dimnames = list(NULL, c("Naive", "aGRAPA", "ONS", "Oracle"), NULL))
MDD_all <- matrix(NA, nrow = N_runs, ncol = 4, dimnames = list(NULL, c("Naive", "aGRAPA", "ONS", "Oracle")))

for (sim in 1:N_runs) {
  sim_data <- simulate_dt(T_sim, mu_break, c_const_fn, rho = 0, sd_scale = 1)
  res <- evaluate_pairwise(sim_data)
  E_all[, , sim] <- as.matrix(res$E)
  Lam_all[, , sim] <- as.matrix(res$Lam)
  MDD_all[sim, ] <- res$MDD
}

# Aggregate for summary and plotting
E_med <- apply(E_all, c(1, 2), median)
Lam_mean <- apply(Lam_all, c(1, 2), mean)
MDD_med <- apply(MDD_all, 2, median)

# --- 4. Plotting the Autopsy ---
par(mfrow = c(2, 1), mar = c(4, 4, 2, 2))
# This is the thesis directory. I currently keep all my simulations there in order not to clutter my main seqcomp working directory.
pdf("C:/Users/MyNew/OneDrive/Documents/Sequentially comparing probabilistic forecasts/simulations/sim_06_systematic_taxonomy.pdf", width = 8, height = 6)

# Plot A: Lambda Trajectories (Mean Behavior)
plot(1:T_sim, Lam_mean[, "Oracle"], type = "l", col = "black", lwd = 2, lty = 2,
     ylim = c(0, 0.5), xlab = "", ylab = expression(E[lambda[t]]),
     main = "Mean Betting Fractions (Observe adaptation to break at t=600)")
lines(1:T_sim, Lam_mean[, "aGRAPA"], col = "red", lwd = 2)
lines(1:T_sim, Lam_mean[, "ONS"], col = "orange", lwd = 2)
lines(1:T_sim, Lam_mean[, "Naive"], col = "gray50", lwd = 2)
abline(v = 600, col = "blue", lty = 3, lwd = 2)

# Plot B: E-Process Trajectories (Median Outcome)
plot(1:T_sim, log10(E_med[, "Oracle"]), type = "l", col = "black", lwd = 2, lty = 2,
     ylim = c(0, log10(max(E_med[, "Oracle"]))), xlab = "Time (t)", ylab = "Log10( Median E-Process )",
     main = "Median Wealth Accumulation")
lines(1:T_sim, log10(E_med[, "aGRAPA"]), col = "red", lwd = 2)
lines(1:T_sim, log10(E_med[, "ONS"]), col = "orange", lwd = 2)
lines(1:T_sim, log10(E_med[, "Naive"]), col = "gray50", lwd = 2)
abline(v = 600, col = "blue", lty = 3, lwd = 2)
legend("topleft", legend = c("Oracle-Kelly", "aGRAPA", "ONS-m", "Naive"),
       col = c("black", "red", "orange", "gray50"), lwd = 2, lty = c(2, 1, 1, 1), bty = "n", cex = 0.9)

dev.off() 
par(mfrow = c(1, 1))

cat("\n--- Median Maximum Drawdown (Risk Tolerance) ---\n")
print(round(MDD_med, 2))

cat("\n--- Non-Visual Summary: The Structural Break (Averaged over paths) ---\n")

lam_pre  <- colMeans(Lam_mean[400:600, ])
lam_post <- colMeans(Lam_mean[800:1000, ])

cat("Average Betting Fraction (Lambda):\n")
cat(sprintf("  Oracle: %.3f  ->  %.3f\n", lam_pre["Oracle"], lam_post["Oracle"]))
cat(sprintf("  ONS-m:  %.3f  ->  %.3f\n", lam_pre["ONS"],    lam_post["ONS"]))
cat(sprintf("  aGRAPA: %.3f  ->  %.3f\n", lam_pre["aGRAPA"], lam_post["aGRAPA"]))
cat(sprintf("  Naive:  %.3f  ->  %.3f\n", lam_pre["Naive"],  lam_post["Naive"]))

# Isolate wealth multipliers strictly by computing ratio *per path*, then taking median
w_pre  <- apply(E_all[600, , ], 1, median)
w_post <- apply(E_all[1000, , ] / E_all[600, , ], 1, median)

cat("\nMedian Wealth Multiplier (Isolated by Regime):\n")
cat(sprintf("  Oracle: %7.1fx pre-break | %7.1fx post-break\n", w_pre["Oracle"], w_post["Oracle"]))
cat(sprintf("  ONS-m:  %7.1fx pre-break | %7.1fx post-break\n", w_pre["ONS"],    w_post["ONS"]))
cat(sprintf("  aGRAPA: %7.1fx pre-break | %7.1fx post-break\n", w_pre["aGRAPA"], w_post["aGRAPA"]))
cat(sprintf("  Naive:  %7.1fx pre-break | %7.1fx post-break\n", w_pre["Naive"],  w_post["Naive"]))





















# =============================================================================
# Step 1: Empirical Type-I Error Control (The Exact Boundary Null)
# Tests: Naive, aGRAPA, ONS-m across Constant, Time-Varying, and Periodic bounds.
# =============================================================================

devtools::load_all()

set.seed(42)
N_sim <- 1000
T_sim <- 1000
alpha <- 0.05
thresh <- 1 / alpha # 20

# -----------------------------------------------------------------------------
# Bound configurations to test under the null
# -----------------------------------------------------------------------------
# 1. Constant bound
c_const_vec <- rep(2.0, T_sim)

# 2. Time-varying predictable bound (smooth oscillation)
c_varying <- 1.5 + 0.8 * sin(2 * pi * seq_len(T_sim) / 50)

# -----------------------------------------------------------------------------
# Tracking arrays for rejection under H0
# -----------------------------------------------------------------------------
rejections <- matrix(
  0L, 
  nrow = 3, ncol = 3,
  dimnames = list(
    c("Constant_c", "Varying_ct", "Periodic_p7"),
    c("Naive", "aGRAPA", "ONS-m")
  )
)

max_E_records <- list(
  Constant_c  = list(Naive = numeric(N_sim), aGRAPA = numeric(N_sim), ONS = numeric(N_sim)),
  Varying_ct  = list(Naive = numeric(N_sim), aGRAPA = numeric(N_sim), ONS = numeric(N_sim)),
  Periodic_p7 = list(Naive = numeric(N_sim), aGRAPA = numeric(N_sim), ONS = numeric(N_sim))
)

cat(sprintf("Running Step 1: Type-I error validation (%d paths, T = %d, alpha = %.2f)...\n", 
            N_sim, T_sim, alpha))

for (sim in seq_len(N_sim)) {
  if (sim %% 200 == 0) cat(sprintf("  Sim %d / %d\n", sim, N_sim))
  
  # Standard normal zero-mean innovation stream
  eps <- rnorm(T_sim, mean = 0, sd = 0.5)
  
  # ---------------------------------------------------------------------------
  # Regime 1: Constant Bound
  # ---------------------------------------------------------------------------
  d1 <- pmin(pmax(eps, -c_const_vec / 2), c_const_vec / 2)
  
  lam_n1 <- 1 / (2 * c_const_vec)
  lam_a1 <- lambda_betting_agrapa(d1, c = c_const_vec)
  lam_o1 <- lambda_betting_ons(d1, c = c_const_vec)
  
  e_n1 <- max(cumprod(1 + lam_n1 * d1))
  e_a1 <- max(cumprod(1 + lam_a1 * d1))
  e_o1 <- max(cumprod(1 + lam_o1 * d1))
  
  if (e_n1 >= thresh) rejections["Constant_c", "Naive"]  <- rejections["Constant_c", "Naive"] + 1L
  if (e_a1 >= thresh) rejections["Constant_c", "aGRAPA"] <- rejections["Constant_c", "aGRAPA"] + 1L
  if (e_o1 >= thresh) rejections["Constant_c", "ONS-m"]  <- rejections["Constant_c", "ONS-m"] + 1L
  
  max_E_records$Constant_c$Naive[sim]  <- e_n1
  max_E_records$Constant_c$aGRAPA[sim] <- e_a1
  max_E_records$Constant_c$ONS[sim]    <- e_o1
  
  # ---------------------------------------------------------------------------
  # Regime 2: Time-Varying Predictable Bound
  # ---------------------------------------------------------------------------
  d2 <- pmin(pmax(eps, -c_varying / 2), c_varying / 2)
  
  lam_n2 <- 1 / (2 * c_varying)
  lam_a2 <- lambda_betting_agrapa(d2, c = c_varying)
  lam_o2 <- lambda_betting_ons(d2, c = c_varying)
  
  e_n2 <- max(cumprod(1 + lam_n2 * d2))
  e_a2 <- max(cumprod(1 + lam_a2 * d2))
  e_o2 <- max(cumprod(1 + lam_o2 * d2))
  
  if (e_n2 >= thresh) rejections["Varying_ct", "Naive"]  <- rejections["Varying_ct", "Naive"] + 1L
  if (e_a2 >= thresh) rejections["Varying_ct", "aGRAPA"] <- rejections["Varying_ct", "aGRAPA"] + 1L
  if (e_o2 >= thresh) rejections["Varying_ct", "ONS-m"]  <- rejections["Varying_ct", "ONS-m"] + 1L
  
  max_E_records$Varying_ct$Naive[sim]  <- e_n2
  max_E_records$Varying_ct$aGRAPA[sim] <- e_a2
  max_E_records$Varying_ct$ONS[sim]    <- e_o2
  
  # ---------------------------------------------------------------------------
  # Regime 3: Periodic Wrapper (Period = 7) on Constant Bound
  # ---------------------------------------------------------------------------
  lam_p_agrapa <- lambda_betting_periodic(d1, c = c_const_vec, period = 7, base_fun = lambda_betting_agrapa)
  lam_p_ons    <- lambda_betting_periodic(d1, c = c_const_vec, period = 7, base_fun = lambda_betting_ons)
  
  e_pa <- max(cumprod(1 + lam_p_agrapa * d1))
  e_po <- max(cumprod(1 + lam_p_ons * d1))
  
  if (e_pa >= thresh) rejections["Periodic_p7", "aGRAPA"] <- rejections["Periodic_p7", "aGRAPA"] + 1L
  if (e_po >= thresh) rejections["Periodic_p7", "ONS-m"]  <- rejections["Periodic_p7", "ONS-m"] + 1L
  
  max_E_records$Periodic_p7$aGRAPA[sim] <- e_pa
  max_E_records$Periodic_p7$ONS[sim]    <- e_po
}

# -----------------------------------------------------------------------------
# Diagnostics & Summary Report
# -----------------------------------------------------------------------------
error_rates <- rejections / N_sim

format_row <- function(k, n) {
  ci <- binom.test(k, n)$conf.int
  sprintf("%.2f%% (95%% CI: [%.2f%%, %.2f%%])", 100 * (k / n), 100 * ci[1], 100 * ci[2])
}

cat("\n===================================================================\n")
cat(sprintf("EMPIRICAL TYPE-I ERROR RATES (Nominal Alpha = %.2f%%, N = %d)\n", 100 * alpha, N_sim))
cat("===================================================================\n")

for (regime in rownames(error_rates)) {
  cat(sprintf("\nRegime: %s\n", regime))
  for (method in colnames(error_rates)) {
    if (regime == "Periodic_p7" && method == "Naive") next
    k <- rejections[regime, method]
    cat(sprintf("  %-8s: %s\n", method, format_row(k, N_sim)))
  }
}

cat("\n===================================================================\n")
cat("MAXIMUM E-PROCESS VALUES ACROSS ALL PATHS (Must rarely exceed 20)\n")
cat("===================================================================\n")
for (regime in names(max_E_records)) {
  cat(sprintf("\nRegime: %s (99th Percentile / Max Observed E_t):\n", regime))
  for (method in names(max_E_records[[regime]])) {
    vals <- max_E_records[[regime]][[method]]
    if (length(vals) == 0 || all(vals == 0)) next
    cat(sprintf("  %-8s: 99th pct = %6.2f | Max = %6.2f\n", 
                method, quantile(vals, 0.99), max(vals)))
  }
}


# =============================================================================
# Step 2: Structural Break Pathology (Varying t*)
# Evaluates aGRAPA (dilution) vs ONS-m (staleness) under late-stage regime shifts.
# =============================================================================

t_stars <- c(100, 300, 600, 800)
T_sim <- 1000
N_runs <- 200

cat("\n========================================================================\n")
cat(sprintf("%-10s | %-25s | %-25s\n", "Break t*", "aGRAPA Post-Break Mult.", "ONS-m Post-Break Mult."))
cat("========================================================================\n")

for (t_star in t_stars) {
  set.seed(2028 + t_star)
  
  mu_break <- function(t) if (t <= t_star) 0.10 else 0.50
  c_const_fn <- function(t) 2.0
  
  w_post_a_runs <- numeric(N_runs)
  w_post_o_runs <- numeric(N_runs)
  
  for (sim in 1:N_runs) {
    sim_data <- simulate_dt(T_sim, mu_break, c_const_fn, rho = 0, sd_scale = 1)
    res <- evaluate_pairwise(sim_data)
    
    # Calculate wealth accumulated strictly AFTER the break
    w_post_a_runs[sim] <- res$E$aGRAPA[T_sim] / res$E$aGRAPA[t_star]
    w_post_o_runs[sim] <- res$E$ONS[T_sim] / res$E$ONS[t_star]
  }
  
  # Median multiplier across all paths
  cat(sprintf("t* = %-5d | %-25.2fx | %-25.2fx\n", 
              t_star, median(w_post_a_runs), median(w_post_o_runs)))
}

# =============================================================================
# Step 3: Catastrophic Reversals & Maximum Drawdown Limits
# Measures the fragility of ceiling-hugging algorithms to single-day shocks.
# =============================================================================

T_sim <- 500
set.seed(2029)

# DGP: 499 days of strong signal, 1 day of absolute worst-case failure
mu_reversal <- function(t) if (t == T_sim) -5.0 else 0.4 
c_const_fn     <- function(t) 2.0 

sim_data <- simulate_dt(T_sim, mu_reversal, c_const_fn, rho = 0, sd_scale = 0.5)

# Verify the shock hit the floor
cat(sprintf("Day %d score diff: %.2f (Min allowed: %.2f)\n\n", 
            T_sim, sim_data$d_t[T_sim], -sim_data$c_t[T_sim]/2))

res <- evaluate_pairwise(sim_data)

# Extract wealth exactly before and after the shock
w_499 <- as.numeric(res$E[T_sim - 1, ])
w_500 <- as.numeric(res$E[T_sim, ])
names(w_499) <- names(w_500) <- colnames(res$E)

pct_loss <- (w_499 - w_500) / w_499 * 100

cat("========================================================================\n")
cat("SINGLE-DAY CATASTROPHIC WEALTH WIPE-OUT (Day 499 -> Day 500)\n")
cat("========================================================================\n")
cat(sprintf("%-10s | %-12s | %-10s\n", "Method", "Lambda @ 500", "Wealth Lost"))
cat("------------------------------------------------------------------------\n")
for (m in c("Oracle", "aGRAPA", "ONS", "Naive")) {
  cat(sprintf("%-10s | %-12.3f | %6.1f%%\n", 
              m, res$Lam[T_sim, m], pct_loss[m]))
}

cat("\n========================================================================\n")
cat("GLOBAL MAXIMUM DRAWDOWN (Peak-to-Trough over whole series)\n")
cat("========================================================================\n")
cat(sprintf("Oracle: %6.2f\nONS-m:  %6.2f\naGRAPA: %6.2f\nNaive:  %6.2f\n", 
            res$MDD["Oracle"], res$MDD["ONS"], res$MDD["aGRAPA"], res$MDD["Naive"]))

cat("\n========================================================================\n")
cat("DIAGNOSTIC: TIMING OF MAXIMUM DRAWDOWN\n")
cat("========================================================================\n")
get_mdd_idx <- function(e) which.max(cummax(e) / e)
cat(sprintf("Oracle MDD occurred at step: %d\n", get_mdd_idx(res$E$Oracle)))
cat(sprintf("ONS-m MDD occurred at step:  %d\n", get_mdd_idx(res$E$ONS)))
cat(sprintf("aGRAPA MDD occurred at step: %d\n", get_mdd_idx(res$E$aGRAPA)))
cat(sprintf("Naive MDD occurred at step:  %d\n", get_mdd_idx(res$E$Naive)))

# =============================================================================
# Step 4: Noise Autocorrelation (AR(1) Dynamics)
# Evaluates algorithmic efficiency under persistent (correlated) noise regimes.
# =============================================================================

T_sim <- 1000
rho_vals <- c(0.0, 0.5, 0.9)
N_runs <- 200

cat("\n================================================================================\n")
cat(sprintf("%-6s | %-15s | %-15s | %-15s | %-15s\n", 
            "Rho", "Oracle Final E", "aGRAPA Final E", "ONS-m Final E", "Naive Final E"))
cat("================================================================================\n")

# Pre-allocate for the second table
mdd_results <- list()

for (r in rho_vals) {
  set.seed(2030 + r * 10) 
  
  final_e <- matrix(NA, nrow = N_runs, ncol = 4, dimnames = list(NULL, c("Oracle", "aGRAPA", "ONS", "Naive")))
  mdd_all <- matrix(NA, nrow = N_runs, ncol = 4, dimnames = list(NULL, c("Oracle", "aGRAPA", "ONS", "Naive")))
  
  for (sim in 1:N_runs) {
    sim_data <- simulate_dt(T_sim, mu_fn = function(t) 0.05, c_fn = function(t) 2.0, 
                            rho = r, sd_scale = 1.0)
    res <- evaluate_pairwise(sim_data)
    
    final_e[sim, "Oracle"] <- res$E$Oracle[T_sim]
    final_e[sim, "aGRAPA"] <- res$E$aGRAPA[T_sim]
    final_e[sim, "ONS"]    <- res$E$ONS[T_sim]
    final_e[sim, "Naive"]  <- res$E$Naive[T_sim]
    mdd_all[sim, ]         <- res$MDD
  }
  
  mdd_results[[as.character(r)]] <- apply(mdd_all, 2, median)
  
  cat(sprintf("r=%.1f | %-15.2f | %-15.2f | %-15.2f | %-15.2f\n", 
              r, median(final_e[, "Oracle"]), median(final_e[, "aGRAPA"]), 
              median(final_e[, "ONS"]), median(final_e[, "Naive"])))
}

cat("\n================================================================================\n")
cat("MEDIAN MAXIMUM DRAWDOWN BY RHO\n")
cat("================================================================================\n")
cat(sprintf("%-6s | %-15s | %-15s | %-15s | %-15s\n", 
            "Rho", "Oracle", "aGRAPA", "ONS-m", "Naive"))
cat("--------------------------------------------------------------------------------\n")

for (r in rho_vals) {
  mdds <- mdd_results[[as.character(r)]]
  cat(sprintf("r=%.1f | %-15.2f | %-15.2f | %-15.2f | %-15.2f\n", 
              r, mdds["Oracle"], mdds["aGRAPA"], mdds["ONS"], mdds["Naive"]))
}

# =============================================================================
# Step 5: Predictable Bound Regimes
# Evaluates algorithm efficiency when c_t dynamically tightens and loosens.
# =============================================================================

T_sim <- 1000
N_runs <- 200

# DGP: Constant weak signal (Lowered to avoid saturating at the 1/c ceiling)
mu_const <- function(t) 0.05

# Regime 1: Constant conservative bound
c_flat <- function(t) 2.0

# Regime 2: Dynamic bound (Tight early, loose late)
c_dyn  <- function(t) if (t <= 500) 0.5 else 2.0

cat("\n========================================================================\n")
cat("STEP 5: PREDICTABLE BOUND REGIMES (Constant vs. Dynamic)\n")
cat("========================================================================\n")

final_e_flat <- matrix(NA, nrow = N_runs, ncol = 4, dimnames = list(NULL, c("Oracle", "aGRAPA", "ONS", "Naive")))
final_e_dyn  <- matrix(NA, nrow = N_runs, ncol = 4, dimnames = list(NULL, c("Oracle", "aGRAPA", "ONS", "Naive")))

lev_flat <- matrix(NA, nrow = N_runs, ncol = 4, dimnames = list(NULL, c("Oracle", "aGRAPA", "ONS", "Naive")))
lev_dyn  <- matrix(NA, nrow = N_runs, ncol = 4, dimnames = list(NULL, c("Oracle", "aGRAPA", "ONS", "Naive")))

for (sim in 1:N_runs) {
  # Use identical seed for both regimes on the same path to perfectly isolate the bound effect
  set.seed(2031 + sim)
  sim_flat <- simulate_dt(T_sim, mu_const, c_flat, rho = 0, sd_scale = 0.5)
  res_flat <- evaluate_pairwise(sim_flat)
  
  set.seed(2031 + sim)
  sim_dyn  <- simulate_dt(T_sim, mu_const, c_dyn,  rho = 0, sd_scale = 0.5)
  res_dyn  <- evaluate_pairwise(sim_dyn)
  
  for (alg in c("Oracle", "aGRAPA", "ONS", "Naive")) {
    final_e_flat[sim, alg] <- res_flat$E[[alg]][T_sim]
    final_e_dyn[sim, alg]  <- res_dyn$E[[alg]][T_sim]
    
    # Normalized Leverage = lambda_t * c_t for the tight regime (1 to 500)
    # Extracted c_t from sim_flat/sim_dyn, not res_flat/res_dyn
    lev_flat[sim, alg] <- mean(res_flat$Lam[[alg]][1:500] * sim_flat$c_t[1:500])
    lev_dyn[sim, alg]  <- mean(res_dyn$Lam[[alg]][1:500]  * sim_dyn$c_t[1:500])
  }
}

fmt <- function(val) sprintf("%12.2fx", val)

cat("\nMedian Terminal Wealth (E_1000):\n")
cat(sprintf("%-10s | %-15s | %-15s\n", "Method", "Flat c=2.0", "Dynamic c_t"))
cat("------------------------------------------------------------\n")
for (alg in c("Oracle", "aGRAPA", "ONS", "Naive")) {
  cat(sprintf("%-10s | %-15s | %-15s\n", 
              alg, fmt(median(final_e_flat[, alg])), fmt(median(final_e_dyn[, alg]))))
}

cat("\nMean Normalized Leverage (lambda_t * c_t) [0.0 to 1.0] (t=1 to 500):\n")
cat(sprintf("%-10s | %-15s | %-15s\n", "Method", "Flat c=2.0", "Dynamic c_t"))
cat("------------------------------------------------------------\n")
for (alg in c("Oracle", "aGRAPA", "ONS", "Naive")) {
  cat(sprintf("%-10s | %14.3f | %14.3f\n", 
              alg, mean(lev_flat[, alg]), mean(lev_dyn[, alg])))
}

# =============================================================================
# Step 6: Period Misspecification & Within-Bucket Drift
# =============================================================================

T_sim <- 1000
N_runs <- 200
c_const_fn <- function(t) 2.0

cat("\n========================================================================\n")
cat("STEP 6A: PERIOD MISSPECIFICATION (True = 5, Guessed = 7)\n")
cat("========================================================================\n")

e_c5_all <- numeric(N_runs)
e_w7_all <- numeric(N_runs)
e_nv_all <- numeric(N_runs)

for (sim in 1:N_runs) {
  set.seed(2032 + sim)
  # DGP: Anomaly every 5 days. Reduced signal (0.2) and increased noise (0.5) to avoid ceiling.
  mu_p5 <- function(t) if (t %% 5 == 0) 0.2 else 0.0
  sim_p5 <- simulate_dt(T_sim, mu_p5, c_const_fn, rho = 0, sd_scale = 0.5)
  
  d_t <- sim_p5$d_t
  c_t <- sim_p5$c_t
  
  lam_correct_5 <- lambda_betting_periodic(d_t, c_t, period = 5, base_fun = lambda_betting_agrapa)
  lam_wrong_7   <- lambda_betting_periodic(d_t, c_t, period = 7, base_fun = lambda_betting_agrapa)
  lam_naive     <- 1 / (2 * c_t) 
  
  e_c5_all[sim] <- max(cumprod(1 + lam_correct_5 * d_t))
  e_w7_all[sim] <- max(cumprod(1 + lam_wrong_7 * d_t))
  e_nv_all[sim] <- max(cumprod(1 + lam_naive * d_t))
}

cat(sprintf("%-20s | %-20s\n", "Configuration", "Median Max E-Process"))
cat("--------------------------------------------------\n")
cat(sprintf("%-20s | %-20.2f\n", "Correct (Period 5)", median(e_c5_all)))
cat(sprintf("%-20s | %-20.2f\n", "Misspecified (Per 7)", median(e_w7_all)))
cat(sprintf("%-20s | %-20.2f\n", "Naive (No Period)", median(e_nv_all)))

cat("\n========================================================================\n")
cat("STEP 6B: WITHIN-BUCKET DRIFT (True = 7, Drifting Magnitude)\n")
cat("========================================================================\n")

lag_oracle <- numeric(N_runs)
lag_ons    <- numeric(N_runs)
lag_agrapa <- numeric(N_runs)

threshold <- 0.40
sundays <- seq(7, T_sim, by = 7)

get_catch_up_lag <- function(lam_seq) {
  sunday_lams <- lam_seq[sundays]
  idx <- which(sunday_lams >= threshold)
  if (length(idx) > 0) idx[1] else Inf
}

for (sim in 1:N_runs) {
  set.seed(2033 + sim)
  # DGP: Anomaly every 7 days, mean drifts upward. Muted to avoid ceiling.
  mu_drift <- function(t) if (t %% 7 == 0) 0.05 + 0.15 * (t / T_sim) else 0.0
  sim_drift <- simulate_dt(T_sim, mu_drift, c_const_fn, rho = 0, sd_scale = 0.5)
  
  d_drift <- sim_drift$d_t
  c_t_drift <- sim_drift$c_t
  
  lam_agrapa_p7 <- lambda_betting_periodic(d_drift, c_t_drift, period = 7, base_fun = lambda_betting_agrapa)
  lam_ons_p7    <- lambda_betting_periodic(d_drift, c_t_drift, period = 7, base_fun = lambda_betting_ons)
  
  lam_oracle_drift <- numeric(T_sim)
  for (t in sundays) {
    lam_oracle_drift[t] <- oracle_kelly_lambda(sim_drift$mu_t[t], sim_drift$sd, c_t_drift[t])
  }
  
  lag_oracle[sim] <- get_catch_up_lag(lam_oracle_drift)
  lag_ons[sim]    <- get_catch_up_lag(lam_ons_p7)
  lag_agrapa[sim] <- get_catch_up_lag(lam_agrapa_p7)
}

fmt_lag <- function(l) if(is.infinite(l)) ">142" else sprintf("%.1f", l)

cat("\nMedian Catch-Up Lag (Number of periods to cross lambda >= 0.40):\n")
cat(sprintf("%-20s | %-20s\n", "Algorithm (Period 7)", "Buckets to cross 0.40"))
cat("--------------------------------------------------\n")
cat(sprintf("%-20s | %-20s\n", "Oracle-Kelly", fmt_lag(median(lag_oracle))))
cat(sprintf("%-20s | %-20s\n", "ONS-m",        fmt_lag(median(lag_ons))))
cat(sprintf("%-20s | %-20s\n", "aGRAPA",       fmt_lag(median(lag_agrapa))))


# =============================================================================
# Step 7: Hyperparameter Sensitivity Analysis
# Tests aGRAPA (kappa, prior_mean) and ONS-m (eta) fragility.
# =============================================================================

T_sim <- 1000
N_runs <- 200

eta_defaults <- 2 / (2 - log(3)) # ~2.218
eta_vals <- c(0.5, 1.0, eta_defaults, 5.0, 10.0)

kappa_vals <- c(0.1, 0.5, 0.9, 1.0)
prior_vals <- c(0.1, 0.5, 0.9)

res_eta   <- matrix(NA, nrow = N_runs, ncol = length(eta_vals))
res_kappa <- matrix(NA, nrow = N_runs, ncol = length(kappa_vals))
res_prior <- matrix(NA, nrow = N_runs, ncol = length(prior_vals))

for (sim in 1:N_runs) {
  set.seed(2034 + sim)
  sim_data <- simulate_dt(T_sim, mu_fn = function(t) 0.15, c_fn = function(t) 2.0, sd_scale = 0.5)
  d_t <- sim_data$d_t
  c_t <- sim_data$c_t
  
  # ONS-m Eta Sweep
  for (i in seq_along(eta_vals)) {
    lam <- lambda_betting_ons(d_t, c_t, eta = eta_vals[i])
    res_eta[sim, i] <- max(cumprod(1 + lam * d_t))
  }
  
  # aGRAPA Kappa Sweep (default prior = 0.5)
  for (i in seq_along(kappa_vals)) {
    lam <- lambda_betting_agrapa(d_t, c_t, kappa = kappa_vals[i], prior_mean = 0.5)
    res_kappa[sim, i] <- max(cumprod(1 + lam * d_t))
  }
  
  # aGRAPA Prior Mean Sweep (default kappa = 0.5)
  for (i in seq_along(prior_vals)) {
    lam <- lambda_betting_agrapa(d_t, c_t, kappa = 0.5, prior_mean = prior_vals[i])
    res_prior[sim, i] <- max(cumprod(1 + lam * d_t))
  }
}

cat("\n========================================================================\n")
cat("ONS-M SENSITIVITY: LEARNING RATE (eta)\n")
cat("========================================================================\n")
for (i in seq_along(eta_vals)) {
  e <- eta_vals[i]
  flag <- if(abs(e - eta_defaults) < 0.01) "(Default)" else ""
  cat(sprintf("  eta = %-5.2f %-10s | Median Max Wealth: %15.2f\n", e, flag, median(res_eta[, i])))
}

cat("\n========================================================================\n")
cat("aGRAPA SENSITIVITY: SHRINKAGE (kappa) & PRIOR MEAN\n")
cat("========================================================================\n")
for (i in seq_along(kappa_vals)) {
  k <- kappa_vals[i]
  flag <- if(k == 0.5) "(Default)" else ""
  cat(sprintf("  kappa = %-3.1f, prior = 0.5 %-9s | Median Max Wealth: %15.2f\n", k, flag, median(res_kappa[, i])))
}

cat("------------------------------------------------------------------------\n")
cat("aGRAPA SENSITIVITY: PRIOR MEAN (0.1 to 0.9) with default kappa = 0.5\n")
cat("------------------------------------------------------------------------\n")
for (i in seq_along(prior_vals)) {
  p <- prior_vals[i]
  flag <- if(p == 0.5) "(Default)" else ""
  cat(sprintf("  kappa = 0.5, prior = %-3.1f %-9s | Median Max Wealth: %15.2f\n", p, flag, median(res_prior[, i])))
}


# =============================================================================
# Step 8: The Exact Dilution Curve (Deterministic DGP)
# Isolates the pure mathematical penalty of the Vovk-Wang closed testing 
# merge, stripped of all statistical noise.
# =============================================================================

# devtools::load_all()
library(scoringRules)

T_sim <- 1000
alpha <- 0.10
m_vals <- c(2, 5, 15, 30, 49)

cat("\n========================================================================\n")
cat("STEP 8: THE EXACT DILUTION CURVE (Deterministic Synthetic DGP)\n")
cat("========================================================================\n")
cat(sprintf("%-6s | %-15s | %-15s | %-15s\n", "m", "aGRAPA (p=7)", "ONS-m (p=7)", "Naive"))
cat("------------------------------------------------------------------------\n")

for (m_curr in m_vals) {
  
  # 1. Create a synthetic, noise-free scores matrix
  scores_mat <- matrix(0, nrow = T_sim, ncol = m_curr)
  
  # Model 1 (Oracle): Score = 1.0 on weekdays (Perfect), 0.0 on Sundays (Failure)
  scores_mat[, 1] <- 1.0
  sundays <- seq(7, T_sim, by = 7)
  scores_mat[sundays, 1] <- 0.0
  
  # Model 2 (Assassin): Score = 1.0 every day 
  # (Ties Oracle on weekdays, beats Oracle on Sundays)
  scores_mat[, 2] <- 1.0
  
  # Models 3+ (Decoys): Score = 0.0 every day 
  # (Absolute garbage, used only to dilute the Assassin's evidence)
  if (m_curr > 2) {
    scores_mat[, 3:m_curr] <- 0.0
  }
  
  # 2. Constant bounds matrix (c = 2.0). Since c/2 = 1.0, |xs| <= c/2 is satisfied.
  C_mat_strong <- matrix(2.0, nrow = m_curr, ncol = m_curr)
  
  # 3. Build Adaptive Betting Arrays
  lam_agrapa <- build_agrapa_betting_array(scores_mat, c_mat = C_mat_strong, period = 7)
  lam_ons    <- build_ons_betting_array(scores_mat, c_mat = C_mat_strong, period = 7)
  
  # 4. Run SMCS
  res_naive  <- smcs_strong(scores_mat, alpha = alpha, method = "betting", c_param = C_mat_strong, lambda_param = NULL)
  res_agrapa <- smcs_strong(scores_mat, alpha = alpha, method = "betting", c_param = C_mat_strong, lambda_param = lam_agrapa)
  res_ons    <- smcs_strong(scores_mat, alpha = alpha, method = "betting", c_param = C_mat_strong, lambda_param = lam_ons)
  
  get_tau <- function(res) {
    idx <- which(res$smcs[, 1] == FALSE)
    if (length(idx) > 0) idx[1] else Inf
  }
  
  fmt <- function(t) if(is.infinite(t)) ">1000" else sprintf("%d", t)
  
  cat(sprintf("m=%-4d | %-15s | %-15s | %-15s\n", 
              m_curr, fmt(get_tau(res_agrapa)), fmt(get_tau(res_ons)), fmt(get_tau(res_naive))))
}

# =============================================================================
# Step 9: Multiplicity Escalation & The Dilution Curve (Stochastic)
# Tests if algorithm rankings flip as the Vovk-Wang closure tax increases.
# =============================================================================

library(scoringRules)

T_sim <- 1000
N_runs <- 50 # 50 paths per m-level for stable medians
alpha <- 0.10
m_vals <- c(2, 10, 25, 49)

cat("\n========================================================================\n")
cat("STEP 9: STOCHASTIC DILUTION CURVE & RANK FLIPPING\n")
cat("========================================================================\n")
cat(sprintf("%-4s | %-15s | %-15s | %-15s\n", "m", "aGRAPA (Med T)", "ONS-m (Med T)", "Naive (Med T)"))
cat("------------------------------------------------------------------------\n")

for (m_curr in m_vals) {
  
  tau_agrapa <- numeric(N_runs)
  tau_ons    <- numeric(N_runs)
  tau_naive  <- numeric(N_runs)
  
  # ---------------------------------------------------------------------------
  # Pre-compute Analytical Worst-Case Bounds (Genuinely Ex-Ante Predictable)
  # Derived from the fixed DGP parameters, avoiding the future-peeking safe_c bug.
  # ---------------------------------------------------------------------------
  eps_vec <- numeric(m_curr)
  eps_vec[1] <- 0.0 # Oracle weekday bias
  if (m_curr >= 2) eps_vec[2] <- 0.2 # Assassin bias
  if (m_curr > 2)  eps_vec[3:m_curr] <- seq(0.5, 1.5, length.out = m_curr - 2) # Decoys
  
  high <- 1e10
  c_weekday <- matrix(0, nrow = m_curr, ncol = m_curr)
  for (i in 1:m_curr) {
    for (j in 1:m_curr) {
      if (i == j) next
      vals_i <- scoringRules::crps_norm(c(high, -high), mean = eps_vec[i], sd = 1)
      vals_j <- scoringRules::crps_norm(c(high, -high), mean = eps_vec[j], sd = 1)
      c_weekday[i, j] <- max(abs(vals_i - vals_j))
    }
  }
  
  eps_sunday <- eps_vec
  eps_sunday[1] <- 1.0 # Oracle Sunday shock bias
  
  c_sunday <- c_weekday
  for (j in 2:m_curr) {
    vals_shock <- scoringRules::crps_norm(c(high, -high), mean = eps_sunday[1], sd = 1)
    vals_j     <- scoringRules::crps_norm(c(high, -high), mean = eps_sunday[j], sd = 1)
    c_sunday[1, j] <- max(abs(vals_shock - vals_j))
    c_sunday[j, 1] <- c_sunday[1, j]
  }
  
  # Global worst-case bound across all days. 
  # eprocess_betting() requires |d_t| <= C / 2. Since |d_t| <= c_uniform, C = 2 * c_uniform.
  c_uniform <- pmax(c_weekday, c_sunday)
  C_mat_strong <- 2 * c_uniform + 1e-4
  
  # ---------------------------------------------------------------------------
  # Run the Monte Carlo Simulation Paths
  # ---------------------------------------------------------------------------
  for (sim in 1:N_runs) {
    set.seed(2035 * m_curr + sim) # Unique sequence per path, reproducible per m
    
    # 1. DGP: Random Walk
    y <- numeric(T_sim)
    y[1] <- rnorm(1)
    for (t in 2:T_sim) y[t] <- rnorm(1, mean = y[t - 1])
    means <- c(0, y[1:(T_sim - 1)])
    
    # 2. Build Scores Matrix
    scores_mat <- matrix(NA, nrow = T_sim, ncol = m_curr)
    
    # Model 1 (Target/Oracle): True model, strongly shocked on Sundays
    scores_mat[, 1] <- crps_normal(mu = means, sigma = rep(1, T_sim), x = y)
    sundays <- seq(7, T_sim, by = 7)
    scores_mat[sundays, 1] <- crps_normal(mu = means[sundays] + 1.0, sigma = rep(1, length(sundays)), x = y[sundays])
    
    # Model 2 (The Assassin): Constant, moderate competitor. No Sunday shock.
    if (m_curr >= 2) {
      scores_mat[, 2] <- crps_normal(mu = means + 0.2, sigma = rep(1, T_sim), x = y)
    }
    
    # Models 3 to m (The Decoys): Progressively terrible noise to dilute the evidence
    # We now loop over the identical eps_vec used in the analytical bound
    if (m_curr > 2) {
      for (i in 3:m_curr) {
        scores_mat[, i] <- crps_normal(mu = means + eps_vec[i], sigma = rep(1, T_sim), x = y)
      }
    }
    
    # 3. Adaptive Arrays (Using the genuinely predictable ex-ante C_mat_strong)
    lam_agrapa <- build_agrapa_betting_array(scores_mat, c_mat = C_mat_strong, period = 7)
    lam_ons    <- build_ons_betting_array(scores_mat, c_mat = C_mat_strong, period = 7)
    
    # 4. Run SMCS
    res_agrapa <- smcs_strong(scores_mat, alpha = alpha, method = "betting", c_param = C_mat_strong, lambda_param = lam_agrapa)
    res_ons    <- smcs_strong(scores_mat, alpha = alpha, method = "betting", c_param = C_mat_strong, lambda_param = lam_ons)
    res_naive  <- smcs_strong(scores_mat, alpha = alpha, method = "betting", c_param = C_mat_strong, lambda_param = NULL)
    
    # 5. Record Time-to-Rejection (When is the Oracle excluded?)
    get_tau <- function(res) {
      idx <- which(res$smcs[, 1] == FALSE)
      if (length(idx) > 0) idx[1] else Inf
    }
    
    tau_agrapa[sim] <- get_tau(res_agrapa)
    tau_ons[sim]    <- get_tau(res_ons)
    tau_naive[sim]  <- get_tau(res_naive)
  }
  
  # Calculate unconditional median (survival style)
  get_med <- function(tau) {
    tau_clean <- ifelse(is.infinite(tau), T_sim + 1, tau)
    med <- median(tau_clean)
    if (med > T_sim) return(">1000") else return(sprintf("%.1f", med))
  }
  
  cat(sprintf("m=%-4d | %-15s | %-15s | %-15s\n", 
              m_curr, get_med(tau_agrapa), get_med(tau_ons), get_med(tau_naive)))
}







# =============================================================================
# Tier B: Quantile Forecasts & The Mechanics of Adaptive Betting
#
# Investigates Naive, Arnold, aGRAPA, and ONS-m betting strategies specifically 
# under the geometry of tick loss, where the bounds c_t are dynamically tied 
# to the spread between the forecasts.
# =============================================================================

devtools::load_all()

# -----------------------------------------------------------------------------
# 1. GARCH(1,1) DGP Generator for Quantile Forecasts
# -----------------------------------------------------------------------------
simulate_garch <- function(T_, omega = 0.05, alpha = 0.15, beta = 0.80) {
  y <- numeric(T_)
  sigma2 <- numeric(T_)
  
  sigma2[1] <- omega / (1 - alpha - beta)
  y[1] <- rnorm(1, mean = 0, sd = sqrt(sigma2[1]))
  
  for (t in 2:T_) {
    sigma2[t] <- omega + alpha * y[t-1]^2 + beta * sigma2[t-1]
    y[t] <- rnorm(1, mean = 0, sd = sqrt(sigma2[t]))
  }
  list(y = y, sigma = sqrt(sigma2))
}

# -----------------------------------------------------------------------------
# 2. Pairwise Tier B Evaluator
# -----------------------------------------------------------------------------
evaluate_quantile_pairwise <- function(q_oracle, q_comp, y, tau) {
  T_ <- length(y)
  
  s_oracle <- tick_loss(q_oracle, y, tau)
  s_comp   <- tick_loss(q_comp,   y, tau)
  xs       <- s_oracle - s_comp
  
  delta_lag1 <- c(0, head(xs, -1))
  arnold_bnds <- lambda_betting_quantile(q_oracle, q_comp, tau, delta_hat_lag1 = delta_lag1)
  c_t <- arnold_bnds$c_t
  
  c_safe <- pmax(c_t, 1e-8)
  
  lam_naive  <- 1 / (2 * c_safe)
  lam_arnold <- pmin(arnold_bnds$lambda_t, 1 / c_safe) 
  lam_agrapa <- lambda_betting_agrapa(xs, c = c_safe)
  lam_ons    <- lambda_betting_ons(xs, c = c_safe)
  
  e_naive  <- cumprod(1 + lam_naive  * xs)
  e_arnold <- cumprod(1 + lam_arnold * xs)
  e_agrapa <- cumprod(1 + lam_agrapa * xs)
  e_ons    <- cumprod(1 + lam_ons    * xs)
  
  get_mdd <- function(e) max(cummax(e) / e)
  
  list(
    E   = data.frame(Naive = e_naive, Arnold = e_arnold, aGRAPA = e_agrapa, ONS = e_ons),
    Lam = data.frame(Naive = lam_naive, Arnold = lam_arnold, aGRAPA = lam_agrapa, ONS = lam_ons),
    c_t = c_t,
    xs  = xs,
    MDD = c(Naive = get_mdd(e_naive), Arnold = get_mdd(e_arnold), aGRAPA = get_mdd(e_agrapa), ONS = get_mdd(e_ons))
  )
}

# =============================================================================
# Step 3: Empirical Type-I Error (Identically Noisy Trackers)
# =============================================================================
cat("========================================================================\n")
cat("TEST 1: TYPE-I ERROR (Identically Noisy Trackers at tau = 0.5)\n")
cat("========================================================================\n")

N_sim <- 500
T_sim <- 500
tau_test <- 0.5
thresh <- 20 

rejections <- c(Naive = 0L, Arnold = 0L, aGRAPA = 0L, ONS = 0L)

set.seed(2026)
for (sim in 1:N_sim) {
  dgp <- simulate_garch(T_sim)
  q_true <- 0 + dgp$sigma * qnorm(tau_test)
  
  # Identical trackers -> Null is true (mean diff = 0)
  q1 <- q_true + rnorm(T_sim, 0, 0.5)
  q2 <- q_true + rnorm(T_sim, 0, 0.5)
  
  res <- evaluate_quantile_pairwise(q1, q2, dgp$y, tau_test)
  
  if (max(res$E$Naive)  >= thresh) rejections["Naive"]  <- rejections["Naive"] + 1L
  if (max(res$E$Arnold) >= thresh) rejections["Arnold"] <- rejections["Arnold"] + 1L
  if (max(res$E$aGRAPA) >= thresh) rejections["aGRAPA"] <- rejections["aGRAPA"] + 1L
  if (max(res$E$ONS)    >= thresh) rejections["ONS"]    <- rejections["ONS"] + 1L
}

cat("Rejection Rates under the Null (Should be <= 5.0%):\n")
print(round(rejections / N_sim * 100, 1))

# =============================================================================
# Step 4: The Tail-Starvation Pathology (tau = 0.05)
# =============================================================================
cat("\n========================================================================\n")
cat("TEST 2: TAIL-STARVATION PATHOLOGY (tau = 0.05, Massive Location Bias)\n")
cat("========================================================================\n")

set.seed(2027)
T_sim <- 1500
tau_tail <- 0.05
dgp <- simulate_garch(T_sim, omega = 0.1, alpha = 0.2, beta = 0.7)

q_oracle <- 0 + dgp$sigma * qnorm(tau_tail)
q_biased <- q_oracle + 1.0  # Massive bias guarantees a mathematically huge signal

res_tail <- evaluate_quantile_pairwise(q_oracle, q_biased, dgp$y, tau_tail)

cat(sprintf("Observed Tail Events (y < q_oracle): %.1f%% (Expected ~5.0%%)\n", 
            mean(dgp$y < q_oracle) * 100))

cat("\nTerminal Wealth (E_1500) under Sparse Information:\n")
print(round(as.numeric(res_tail$E[T_sim, ]), 1))

# =============================================================================
# Step 5: Volatility Clustering Resilience (High GARCH Volatility + tau = 0.5)
# =============================================================================
cat("\n========================================================================\n")
cat("TEST 3: VOLATILITY CLUSTERING RESILIENCE (High Volatility Clustering, tau = 0.5)\n")
cat("========================================================================\n")

set.seed(2028)
T_sim <- 1000
tau_med <- 0.50
dgp <- simulate_garch(T_sim, omega = 0.1, alpha = 0.4, beta = 0.5)

q_oracle <- rep(0, T_sim)
q_static <- rep(0.5, T_sim) 

res_whip <- evaluate_quantile_pairwise(q_oracle, q_static, dgp$y, tau_med)

cat("Terminal Wealth (E_1000):\n")
print(round(as.numeric(res_whip$E[T_sim, ]), 1))
cat("\nMax Drawdown (Fragility to Volatility Spikes):\n")
print(round(res_whip$MDD, 2))

# =============================================================================
# Step 6: The Tight-Bound Trap (Microscopic c_t)
# =============================================================================
cat("\n========================================================================\n")
cat("TEST 4: THE TIGHT-BOUND TRAP (Microscopic c_t)\n")
cat("========================================================================\n")

set.seed(2029)
T_sim <- 1000
tau_med <- 0.50
dgp <- simulate_garch(T_sim)

q_oracle <- rep(0, T_sim)
q_micro  <- q_oracle + 0.001 * rep(c(1, -1), T_sim / 2) 

res_trap <- evaluate_quantile_pairwise(q_oracle, q_micro, dgp$y, tau_med)

cat(sprintf("Average Bound (c_t): %.5f\n", mean(res_trap$c_t)))
cat(sprintf("Naive Lambda Ceiling: %.1f (Causes geometric decay via volatility drag)\n", mean(1 / (2 * res_trap$c_t))))

cat("\nTerminal Wealth (E_1000) under micro-variance:\n")
print(round(as.numeric(res_trap$E[T_sim, ]), 1))
cat("\nAverage Betting Fraction Played:\n")
print(round(colMeans(res_trap$Lam), 1))

# =============================================================================
# Step 7: Multiplicity Escalation & The Dilution Tax (Tier B)
# =============================================================================
cat("\n========================================================================\n")
cat("TEST 5: SMCS DILUTION TAX (Quantile Array Builder, m = 49)\n")
cat("========================================================================\n")

set.seed(2030)
# Increased T_sim by 10x to allow the subtle GARCH signal to accumulate
T_sim <- 8000 
m_vals <- c(2, 10, 25, 49)
tau_test <- 0.50
alpha <- 0.10

dgp <- simulate_garch(T_sim, omega = 0.05, alpha = 0.15, beta = 0.8)
q_oracle <- rep(0, T_sim)

cat(sprintf("%-4s | %-12s | %-12s | %-15s\n", "m", "Arnold Tau", "aGRAPA Tau", "aGRAPA Final E[,2]"))
cat("----------------------------------------------------------\n")

for (m_curr in m_vals) {
  forecasts <- matrix(NA, nrow = T_sim, ncol = m_curr)
  
  # Oracle: Hit with a catastrophic Sunday Shock
  forecasts[, 1] <- q_oracle
  sundays <- seq(7, T_sim, by = 7)
  forecasts[sundays, 1] <- q_oracle[sundays] + 1.5 
  
  # Assassin: A steady competitor with a fixed +0.3 bias. 
  if (m_curr >= 2) forecasts[, 2] <- q_oracle + 0.30
  
  # Decoys: Progressively worse noise to dilute the evidence
  if (m_curr > 2) {
    biases <- seq(0.5, 2.0, length.out = m_curr - 2)
    for (i in 3:m_curr) forecasts[, i] <- q_oracle + biases[i - 2]
  }
  
  scores_mat <- matrix(NA, nrow = T_sim, ncol = m_curr)
  for (i in 1:m_curr) scores_mat[, i] <- tick_loss(forecasts[, i], dgp$y, tau_test)
  
  bnds <- build_quantile_betting_arrays(forecasts, scores_mat, tau_test)
  
  res_arnold <- smcs_strong(
    scores_mat, alpha = alpha, method = "betting", 
    c_param = bnds$c_array, lambda_param = bnds$lambda_array
  )
  
  lam_agrapa_arr <- build_agrapa_betting_array(scores_mat, c_mat = bnds$c_array, period = 7)
  res_agrapa <- smcs_strong(
    scores_mat, alpha = alpha, method = "betting", 
    c_param = bnds$c_array, lambda_param = lam_agrapa_arr
  )
  
  # Track rejection of the Assassin (Model 2)
  get_tau <- function(res) {
    idx <- which(res$smcs[, 2] == FALSE)
    if (length(idx) > 0) idx[1] else paste0(">", T_sim)
  }
  
  # Diagnostic: the raw unadjusted evidence against the Assassin at the end of the run
  final_e_raw <- res_agrapa$E_i_dot[T_sim, 2]
  
  cat(sprintf("m=%-2d | %-12s | %-12s | %-15.2f\n", 
              m_curr, get_tau(res_arnold), get_tau(res_agrapa), final_e_raw))
}



