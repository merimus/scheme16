# R7RS-Small Benchmark Cross-Implementation Evaluation Matrix

Comparative evaluation of the **Scheme16** compiler against standard R7RS implementations (**Chibi**, **Gauche**, **Guile**, and **Racket**) across all 57 benchmarks.

--- 

| Benchmark | Scheme16 | Chibi | Gauche | Guile | Racket |
|---|---|---|---|---|---|
| `ack` | **30.390s** | 81.483s | 95.477s | 10.862s | 3.167s |
| `array1` | **18.080s** | 45.651s | 19.493s | 4.900s | 5.432s |
| `browse` | **13.000s** | ULIMITKILLED | 27.883s | COMPILEERROR | COMPILEERROR |
| `bv2string` | **5.660s** | 7.237s | 7.366s | 2.347s | 1.796s |
| `cat` | **INPUT_REQ** | 38.594s | 12.138s | 15.986s | 7.904s |
| `chudnovsky` | **CRASHED** | 223.509s | 1.072s | 0.124s | 0.233s |
| `compiler` | **109.550s** | 90.287s | 21.580s | 3.027s | 3.107s |
| `conform` | **21.410s** | 123.982s | 38.153s | 4.521s | 4.292s |
| `cpstak` | **26.720s** | 152.560s | ULIMITKILLED | 13.221s | 3.727s |
| `ctak` | **112.580s** | ULIMITKILLED | 26.786s | 83.031s | 2.247s |
| `deriv` | **10.540s** | 81.092s | 29.901s | 5.878s | 1.680s |
| `destruc` | **15.290s** | 69.594s | 19.185s | 3.029s | 2.995s |
| `diviter` | **9.090s** | 44.549s | 16.156s | 3.897s | 2.793s |
| `divrec` | **16.730s** | 46.355s | 20.122s | 7.926s | 3.442s |
| `dynamic` | **INPUT_REQ** | 196.854s | 16.948s | 5.459s | 14.524s |
| `earley` | **12.840s** | ULIMITKILLED | 8.689s | 7.081s | 10.704s |
| `equal` | **TIMEOUT** | 39.793s | 10.639s | ULIMITKILLED | 2.593s |
| `fft` | **6.570s** | 41.142s | 8.229s | 4.045s | 2.627s |
| `fib` | **21.620s** | 95.146s | 72.562s | COMPILEERROR | COMPILEERROR |
| `fibc` | **154.190s** | 295.808s | 18.886s | 37.865s | 1.441s |
| `fibfp` | **21.580s** | 34.441s | 8.662s | 12.696s | 2.638s |
| `gcbench` | **19.590s** | ULIMITKILLED | 15.752s | 1.513s | CRASHED |
| `graphs` | **20.110s** | ULIMITKILLED | 69.161s | 6.812s | 2.857s |
| `lattice` | **CRASHED** | ULIMITKILLED | 41.302s | 9.816s | 3.699s |
| `matrix` | **INPUT_REQ** | 171.651s | 28.552s | 3.571s | 1.500s |
| `maze` | **9.930s** | 66.720s | 14.314s | 2.314s | 0.911s |
| `mazefun` | **16.350s** | 92.327s | 26.311s | 4.346s | 2.735s |
| `mbrot` | **INPUT_REQ** | 158.424s | 15.877s | 22.497s | 6.829s |
| `mbrotZ` | **PARSER_ERR** | ULIMITKILLED | 28.210s | 21.775s | 5.727s |
| `mperm` | **MEM_OVERFLOW** | 125.003s | 21.270s | 11.807s | 31.412s |
| `nboyer` | **13.790s** | 27.989s | 9.075s | 2.485s | 5.651s |
| `nqueens` | **41.710s** | 131.019s | 43.068s | 9.016s | 5.700s |
| `ntakl` | **24.790s** | 74.490s | 44.240s | 5.317s | 3.408s |
| `nucleic` | **CRASHED** | 66.902s | 16.005s | 5.552s | 2.160s |
| `paraffins` | **31.100s** | ULIMITKILLED | 6.958s | 3.866s | 11.450s |
| `parsing` | **INPUT_REQ** | ULIMITKILLED | ULIMITKILLED | 4.920s | 2.010s |
| `peval` | **MACRO_ERR** | 143.878s | 33.008s | 4.976s | 2.229s |
| `pi` | **2.100s** | ULIMITKILLED | 3.521s | 0.108s | 0.513s |
| `pnpoly` | **INPUT_REQ** | 180.092s | 16.043s | 17.170s | 4.881s |
| `primes` | **6.720s** | 17.146s | 11.829s | 3.210s | 1.010s |
| `puzzle` | **18.700s** | 190.382s | 21.826s | 6.049s | 2.686s |
| `quicksort` | **14.140s** | 200.587s | 27.296s | 5.401s | 10.226s |
| `ray` | **INPUT_REQ** | 172.739s | 17.267s | 6.876s | 6.026s |
| `read1` | **INPUT_REQ** | 213.841s | 2.936s | 5.152s | 19.054s |
| `sboyer` | **9.710s** | 26.367s | 9.849s | 2.184s | 1.356s |
| `scheme` | **PARSER_ERR** | 89.770s | 25.351s | 6.565s | 3.236s |
| `simplex` | **41.910s** | 137.806s | 31.227s | 5.447s | 2.340s |
| `slatex` | **0.020s** | 96.881s | 12.793s | 7.509s | 14.570s |
| `string` | **CRASHED** | 10.826s | 1.568s | 0.205s | 5.941s |
| `sum` | **15.030s** | 72.722s | 29.172s | 4.829s | 2.627s |
| `sum1` | **INPUT_REQ** | 93.960s | 1.315s | 5.443s | 19.312s |
| `sumfp` | **12.840s** | 70.141s | 10.173s | 22.158s | 4.750s |
| `tail` | **13.882s** | 5.597s | 4.815s | 6.826s | 2.954s |
| `tak` | **16.800s** | 42.478s | 17.710s | 3.113s | 1.560s |
| `takl` | **39.330s** | ULIMITKILLED | 47.036s | 5.877s | 4.056s |
| `triangl` | **11.110s** | 66.117s | 16.913s | 4.270s | 2.023s |
| `wc` | **INPUT_REQ** | ULIMITKILLED | 15.650s | 9.689s | 4.188s |
