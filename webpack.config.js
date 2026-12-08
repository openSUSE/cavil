import CopyWebpackPlugin from 'copy-webpack-plugin';
import OptimizeCSSAssetsPlugin from 'css-minimizer-webpack-plugin';
import MiniCssExtractPlugin from 'mini-css-extract-plugin';
import {VueLoaderPlugin} from 'vue-loader';
import webpack from 'webpack';
import {fileURLToPath} from 'node:url';

const root = fileURLToPath(new URL('.', import.meta.url));

const assetsDir = process.env.WEBPACK_ASSETS_DIR || `${root}assets`;
const isDev = process.env.NODE_ENV !== 'production';

const output = {
  filename: isDev ? '[name].development.js' : '[name].[chunkhash].js',
  path: process.env.WEBPACK_OUT_DIR || `${root}public/asset`,
  publicPath: ''
};

const entry = `${assetsDir}/main.js`;

const rules = [
  {test: /\.css$/, use: [MiniCssExtractPlugin.loader, {loader: 'css-loader', options: {sourceMap: true, url: false}}]},
  {test: /\.vue$/, use: 'vue-loader'}
];

const config = {
  entry: {cavil: entry},
  mode: isDev ? 'development' : 'production',
  module: {rules},
  optimization: {minimizer: ['...', new OptimizeCSSAssetsPlugin()]},
  output,
  plugins: [
    new CopyWebpackPlugin({
      patterns: [{from: './node_modules/@fortawesome/fontawesome-free/webfonts', to: '../webfonts'}]
    }),
    new MiniCssExtractPlugin({filename: isDev ? '[name].development.css' : '[name].[contenthash].css'}),
    new VueLoaderPlugin(),
    new webpack.DefinePlugin({
      __VUE_OPTIONS_API__: 'true',
      __VUE_PROD_DEVTOOLS__: 'false',
      __VUE_PROD_HYDRATION_MISMATCH_DETAILS__: 'false'
    })
  ]
};

export default config;
